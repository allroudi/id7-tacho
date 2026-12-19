import SwiftUI

struct ContentView: View {
    @EnvironmentObject var obd: OBDSession
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DashboardView().tabItem { Label("Anzeige", systemImage: "gauge.with.dots.needle.67percent") }.tag(0)
            CellsView().tabItem { Label("Zellen", systemImage: "square.grid.3x3") }.tag(1)
            ConnectionView().tabItem { Label("Adapter", systemImage: "antenna.radiowaves.left.and.right") }.tag(2)
        }
        .onChange(of: tab) { _, t in obd.cellsVisible = (t == 1) }
    }
}

// MARK: Digitale Anzeige

struct Tile: View {
    let title: String, value: String, unit: String
    var color: Color = .white
    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.4).lineLimit(1).foregroundStyle(color)
            Text(unit).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.07)))
    }
}

struct DashboardView: View {
    @EnvironmentObject var obd: OBDSession

    private func f(_ v: Double?, _ d: Int = 0) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "–" }

    var body: some View {
        // Tick, damit Werte nach Ablauf ihrer Frische wieder „–“ zeigen
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 10) {
                Text(obd.status).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                VStack(spacing: 2) {
                    Text(f(obd.speed)).font(.system(size: 150, weight: .heavy, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.3).lineLimit(1)
                    Text("km/h").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 10) {
                    Tile(title: obd.charging ? "Ladeleistung" : "Leistung",
                         value: f(obd.charging ? obd.power.map { -$0 } : obd.power, 1), unit: "kW",
                         color: (obd.power ?? 0) < 0 ? .green : .white)
                    VStack(spacing: 6) {
                        Tile(title: "Akku", value: f(obd.soc), unit: "%", color: socColor)
                        ProgressView(value: (obd.soc ?? 0) / 100).tint(socColor)
                    }
                }
                HStack(spacing: 10) {
                    Tile(title: "Reichweite", value: f(obd.rangeKm), unit: "km")
                    Tile(title: "Akku-Temp.", value: f(obd.batTemp, 1), unit: "°C")
                    Tile(title: "Spannung", value: f(obd.voltage), unit: "V")
                }
                .frame(height: 130)
            }
            .padding()
        }
    }

    private var socColor: Color {
        guard let s = obd.soc else { return .white }
        return s < 15 ? .red : s < 30 ? .orange : .green
    }
}

// MARK: Zellen

struct CellsView: View {
    @EnvironmentObject var obd: OBDSession

    var body: some View {
        let vs = obd.cells.compactMap { $0 }.sorted()
        let median = vs.isEmpty ? 0 : vs[vs.count / 2]
        VStack(spacing: 8) {
            HStack {
                Text("min \(vs.first.map { String(format: "%.3f", $0) } ?? "–") V")
                Spacer()
                Text("Δ \(vs.count > 1 ? String(format: "%.0f", ((vs.last ?? 0) - (vs.first ?? 0)) * 1000) : "–") mV")
                Spacer()
                Text("max \(vs.last.map { String(format: "%.3f", $0) } ?? "–") V")
            }.font(.footnote.monospacedDigit())
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 4) {
                    ForEach(0..<96, id: \.self) { i in
                        let v = obd.cells[i]
                        let dev = v.map { median - $0 } ?? 0     // wie weit unter dem Median
                        VStack(spacing: 0) {
                            Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(v.map { String(format: "%.3f", $0) } ?? "–").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RoundedRectangle(cornerRadius: 6).fill(dev > 0.030 ? Color.red.opacity(0.6) : dev > 0.015 ? Color.orange.opacity(0.5) : Color.white.opacity(0.07)))
                    }
                }
            }
            Text("Orange/Rot: Zelle liegt deutlich unter dem Median aller Zellen.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: Adapter / Protokoll

struct ConnectionView: View {
    @EnvironmentObject var obd: OBDSession

    var body: some View { InnerBody(link: obd.link) }

    struct InnerBody: View {
        @ObservedObject var link: BLELink
        @EnvironmentObject var obd: OBDSession
        var body: some View {
            NavigationStack {
                List {
                    Section("Adapter") {
                        LabeledContent("Status", value: link.state.rawValue)
                        LabeledContent("Gemerkter Adapter", value: link.deviceName.isEmpty ? "keiner" : link.deviceName)
                        Button("Adapter neu suchen / wechseln") { link.forgetAndRescan() }
                        Button("Jetzt verbinden") { link.startAuto() }
                    }
                    if !link.found.isEmpty && link.deviceName.isEmpty {
                        Section("Gefundene Geräte") {
                            ForEach(link.found, id: \.identifier) { p in
                                Button(p.name ?? p.identifier.uuidString) { link.connect(p) }
                            }
                        }
                    }
                    Section("Protokoll") {
                        ForEach(Array(obd.logLines.suffix(60).enumerated()), id: \.offset) { _, l in
                            Text(l).font(.system(size: 11, design: .monospaced))
                        }
                        Button("Protokoll kopieren") { UIPasteboard.general.string = obd.logLines.joined(separator: "\n") }
                    }
                    Section { Text("Nur lesend: Es werden keine Werte ins Auto geschrieben und keine Fehler gelöscht.").font(.footnote) }
                }
                .navigationTitle("Adapter")
            }
        }
    }
}
