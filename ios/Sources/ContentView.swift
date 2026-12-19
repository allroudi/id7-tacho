import SwiftUI

struct ContentView: View {
    @EnvironmentObject var obd: OBDSession
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DashboardView(tab: $tab).tabItem { Label("Anzeige", systemImage: "gauge.with.dots.needle.67percent") }.tag(0)
            CellsView().tabItem { Label("Zellen", systemImage: "square.grid.3x3") }.tag(1)
            TempView().tabItem { Label("Temp.", systemImage: "thermometer.medium") }.tag(4)
            DTCView().tabItem { Label("Fehler", systemImage: "exclamationmark.triangle") }.tag(3)
            ConnectionView().tabItem { Label("Adapter", systemImage: "antenna.radiowaves.left.and.right") }.tag(2)
        }
        .onChange(of: tab) { _, t in obd.cellsVisible = (t == 1); obd.tempVisible = (t == 4) }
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
    @Binding var tab: Int
    @Environment(\.verticalSizeClass) private var vsc

    private func f(_ v: Double?, _ d: Int = 0) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "–" }
    private var landscape: Bool { vsc == .compact }

    private var speedView: some View {
        VStack(spacing: 2) {
            Text(f(obd.speed)).font(.system(size: landscape ? 190 : 150, weight: .heavy, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.3).lineLimit(1)
            Text("km/h").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var powerTile: some View {
        Tile(title: obd.charging ? "Ladeleistung" : "Leistung",
             value: f(obd.charging ? obd.power.map { -$0 } : obd.power, 1), unit: "kW",
             color: (obd.power ?? 0) < 0 ? .green : .white)
    }

    private var fastTile: some View {
        Tile(title: obd.charging ? "Ladeleistung" : "Laden max. ≈",
             value: obd.charging ? f(obd.power.map { -$0 }, 1) : (obd.fastChargeEstimate.map(String.init) ?? "–"), unit: "kW")
    }

    /// Im Querformat blendet die App die untere Leiste aus; die Seiten wechselt man über das Menü oben rechts.
    private var header: some View {
        HStack {
            Text(obd.status).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if landscape {
                Menu {
                    Button("Zellen") { tab = 1 }
                    Button("Temperaturen") { tab = 4 }
                    Button("Fehler") { tab = 3 }
                    Button("Adapter") { tab = 2 }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            }
        }
    }

    var body: some View {
        // Tick, damit Werte nach Ablauf ihrer Frische wieder „–“ zeigen
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 6) {
                header
                if landscape {
                    HStack(spacing: 10) {
                        speedView
                        VStack(spacing: 10) {
                            HStack(spacing: 10) { powerTile; AkkuTile() }
                            HStack(spacing: 10) { EcoTile(); fastTile }
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    speedView
                    HStack(spacing: 10) { powerTile; AkkuTile() }.frame(height: 230)
                    HStack(spacing: 10) { EcoTile(); fastTile }.frame(height: 150)
                }
            }
            .padding(landscape ? 8 : 16)
        }
        .toolbar(landscape ? .hidden : .visible, for: .tabBar)
    }
}

// MARK: Akku (Ladestand, Reichweite, Energieinhalt, Temperatur)

struct AkkuTile: View {
    @EnvironmentObject var obd: OBDSession

    private func f(_ v: Double?, _ d: Int = 0) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "–" }
    private var col: Color { guard let s = obd.soc else { return .white }; return s < 15 ? .red : s < 30 ? .orange : .green }

    var body: some View {
        VStack(spacing: 6) {
            Text("Akku").font(.footnote).foregroundStyle(.secondary)
            Text(f(obd.soc) + " %").font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.4).lineLimit(1).foregroundStyle(col)
            ProgressView(value: (obd.soc ?? 0) / 100).tint(col)
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                row("Reichweite", f(obd.rangeKm) + " km")
                row("Energie", f(obd.energyKWh, 1) + " kWh")
                row("Temperatur", f(obd.batTemp, 1) + " °C")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.07)))
    }

    private func row(_ t: String, _ v: String) -> some View {
        HStack {
            Text(t).font(.footnote).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            Text(v).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

// MARK: Eco-Tempo

struct EcoTile: View {
    @EnvironmentObject var obd: OBDSession

    private func effColor(_ e: Double) -> Color { e >= 92 ? .green : e >= 80 ? .yellow : .red }

    var body: some View {
        let road = obd.road.current
        let info = obd.ecoInfo
        let eff = info.eff.map(Double.init)
        let col = eff.map(effColor) ?? .white
        VStack(spacing: 4) {
            Text("Eco · \(road.name)\(obd.road.manual != nil ? " ✎" : obd.road.viaGPS ? " · GPS" : "")\(info.eff.map { " · \($0) %" } ?? "")")
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Text("\(info.vopt)").font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(col)
            Text("km/h Eco-Tempo").font(.footnote).foregroundStyle(.secondary)
            EcoBar(model: obd.eco, road: road, speed: obd.speed, vopt: Double(info.vopt))
                .frame(height: 12)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(col.opacity(eff == nil ? 0 : 0.8), lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { obd.cycleRoad() }   // auto → Stadt → Landstraße → Autobahn
    }
}

/// Farbbalken 20–150 km/h: grün = nah am Optimum, gelb = mäßig, rot = ungünstig. Dünner Strich = Optimum, dicker = aktuelles Tempo.
struct EcoBar: View {
    let model: EcoModel, road: Road, speed: Double?, vopt: Double
    private let lo = 20.0, hi = 150.0

    var body: some View {
        let bc = road.range.map { model.cost(Double($0)) }.min() ?? 1
        let stops: [Gradient.Stop] = (0...24).map { k in
            let v = lo + (hi - lo) * Double(k) / 24
            let e = min(100, bc / model.cost(max(v, 20)) * 100)
            return .init(color: e >= 92 ? .green : e >= 80 ? .yellow : .red, location: Double(k) / 24)
        }
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing))
                Rectangle().fill(Color.white.opacity(0.7)).frame(width: 2).offset(x: g.size.width * CGFloat((vopt - lo) / (hi - lo)) - 1)
                if let v = speed {
                    Rectangle().fill(Color.white).frame(width: 5).offset(x: g.size.width * CGFloat(min(1, max(0, (v - lo) / (hi - lo)))) - 2.5)
                }
            }
        }
    }
}

// MARK: Fehlerspeicher

struct DTCView: View {
    @EnvironmentObject var obd: OBDSession

    private func color(_ lvl: Int) -> Color { lvl >= 2 ? .red : .orange }

    var body: some View {
        let all = obd.dtcResults.flatMap { $0.faults }
        let worst = all.map { $0.level }.max() ?? 0
        NavigationStack {
            List {
                Section {
                    Button(obd.dtcBusy ? "Lese …" : "Fehlerspeicher auslesen") { obd.startDtcScan() }.disabled(obd.dtcBusy)
                    if !obd.dtcMsg.isEmpty { Text(obd.dtcMsg).font(.footnote).foregroundStyle(.secondary) }
                    if obd.dtcTime != nil {
                        HStack {
                            Circle().fill(all.isEmpty ? Color.green : color(worst)).frame(width: 14, height: 14)
                            Text(all.isEmpty ? "Keine Fehler gespeichert" : "\(all.count) Fehler, davon \(all.filter { $0.level >= 2 }.count) kritisch").bold()
                        }
                    }
                }
                ForEach(obd.dtcResults) { e in
                    Section(e.name + " (0x" + e.addr + ")") {
                        switch e.state {
                        case .none: Text("keine Antwort").foregroundStyle(.secondary)
                        case .notSupported: Text("nicht unterstützt").foregroundStyle(.secondary)
                        case .ok:
                            if e.faults.isEmpty { Text("keine Fehler").foregroundStyle(.green) }
                            ForEach(e.faults) { x in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Circle().fill(color(x.level)).frame(width: 10, height: 10)
                                        Text(x.code).font(.system(.body, design: .monospaced)).bold()
                                        Spacer()
                                        Text(x.state).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Text(x.info).font(.callout)
                                    Text(x.rate.text).font(.caption).foregroundStyle(color(x.level))
                                }
                            }
                        }
                    }
                }
                if !obd.dtcResults.isEmpty {
                    Section {
                        Button("Liste kopieren") { UIPasteboard.general.string = dtcText() }
                        Text("Grobe Einstufung, keine Werkstattdiagnose. Zeig die Liste im Zweifel einer Werkstatt. Nur Lesen – es wird nichts gelöscht.").font(.footnote)
                    }
                }
            }
            .navigationTitle("Fehlerspeicher")
        }
    }

    private func dtcText() -> String {
        var lines = ["ID.7 Fehlerspeicher " + (obd.dtcTime.map { $0.formatted() } ?? "")]
        for e in obd.dtcResults {
            lines.append("\(e.name) (0x\(e.addr)): " + (e.state == .ok ? (e.faults.isEmpty ? "keine Fehler" : "") : e.state == .notSupported ? "nicht unterstützt" : "keine Antwort"))
            for x in e.faults { lines.append("  \(x.code) \(x.hex) \(x.state) Status \(x.status) | \(x.info)") }
        }
        return lines.joined(separator: "\n")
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
                        .background(RoundedRectangle(cornerRadius: 6).fill(v == nil ? Color.white.opacity(0.07) : dev > 0.030 ? Color.red.opacity(0.65) : dev > 0.015 ? Color.orange.opacity(0.6) : Color.green.opacity(0.45)))
                    }
                }
            }
            Text("Grün: unauffällig. Orange: ab 15 mV, Rot: ab 30 mV unter dem Median aller Zellen. Grau: noch kein Wert.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: Adapter / Protokoll

struct ConnectionView: View {
    @EnvironmentObject var obd: OBDSession

    var body: some View { InnerBody(link: obd.link, loc: obd.locator) }

    struct InnerBody: View {
        @ObservedObject var link: BLELink
        @ObservedObject var loc: RoadLocator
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
                    Section("Straßentyp") {
                        Toggle("Straßentyp per GPS (online, OpenStreetMap)", isOn: $loc.enabled)
                        LabeledContent("Status", value: loc.status)
                        Button("Kartencache löschen") { loc.clearCache() }
                        Text("Aus: Erkennung nur über das Tempo. An (Standard): Nur während der Fahrt werden grobe Kachel-Koordinaten (~1 km) ohne Kennung an overpass-api.de gesendet; Ergebnisse bleiben auf dem Gerät. Der Server sieht dabei die IP-Adresse. Manuelle Auswahl hat immer Vorrang.").font(.footnote)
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

// MARK: Temperaturen

struct TempView: View {
    @EnvironmentObject var obd: OBDSession

    private struct Row: Identifiable { let id: String; let label: String; let unit: String; let digits: Int }
    private let sections: [(String, [Row])] = [
        ("Akku", [Row(id: "batTemp", label: "Akku", unit: "°C", digits: 1), Row(id: "bIn", label: "Kühlmittel Ein", unit: "°C", digits: 1), Row(id: "bOut", label: "Kühlmittel Aus", unit: "°C", digits: 1)]),
        ("Antrieb", [Row(id: "mot", label: "Motor", unit: "°C", digits: 1)]),
        ("Klimaanlage", [Row(id: "acPow", label: "Kompressor", unit: "kW", digits: 1), Row(id: "acRpm", label: "Drehzahl", unit: "U/min", digits: 0),
                         Row(id: "evap", label: "Verdampfer", unit: "°C", digits: 1), Row(id: "cabin", label: "Innenraum", unit: "°C", digits: 1), Row(id: "outT", label: "Außen", unit: "°C", digits: 1)])
    ]

    private func text(_ r: Row) -> String {
        guard let v = obd.val(r.id, maxAge: 120) else { return "–" }
        if r.unit == "°C" && !(-60...200).contains(v) { return "–" }      // unplausibel
        return String(format: "%.\(r.digits)f", v) + " " + r.unit
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                List {
                    ForEach(sections, id: \.0) { s in
                        Section(s.0) {
                            ForEach(s.1) { r in
                                LabeledContent(r.label) { Text(text(r)).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit() }
                            }
                        }
                    }
                    Section { Text("Die Werte werden nur abgefragt, solange diese Seite offen ist. „–“ heißt: Das Steuergerät antwortet nicht oder der Wert ist am ID.7 nicht verfügbar.").font(.footnote) }
                }
            }
            .navigationTitle("Temperaturen")
        }
    }
}
