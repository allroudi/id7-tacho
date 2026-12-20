import Foundation
import SwiftUI
import Charts

/// Eine Fahrt (ohne Positionsdaten – nur Summen).
struct TripRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var start = Date()
    var end = Date()
    var km = 0.0
    var kWh = 0.0            // netto, inkl. Rekuperation
    var regenKWh = 0.0       // zurückgewonnene Energie
    var movingSec = 0.0
    var maxSpeed = 0.0
    var socStart: Double?
    var socEnd: Double?
    var effSum = 0.0         // Summe der Effizienz-Werte (nur ab 20 km/h), für den Mittelwert
    var effN = 0

    var avgCons: Double? { km >= 0.5 ? kWh / km * 100 : nil }
    var avgSpeed: Double? { movingSec > 30 ? km / movingSec * 3600 : nil }
    var effAvg: Int? { effN > 10 ? Int((effSum / Double(effN)).rounded()) : nil }
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var trips: [TripRecord] = []     // neueste zuerst
    private let url: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return d.appendingPathComponent("trips.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), let t = try? JSONDecoder().decode([TripRecord].self, from: d) { trips = t }
    }
    func add(_ t: TripRecord) {
        trips.insert(t, at: 0)
        if trips.count > 500 { trips.removeLast(trips.count - 500) }
        save()
    }
    func remove(_ ids: Set<UUID>) { trips.removeAll { ids.contains($0.id) }; save() }
    func removeAll() { trips = []; save() }
    private func save() {
        if let d = try? JSONEncoder().encode(trips) { try? d.write(to: url, options: .atomic) }
    }

    var csv: String {
        let f = ISO8601DateFormatter()
        var s = "Start;Ende;km;kWh;kWh/100km;Ø km/h;Max km/h;Ladestand Start;Ladestand Ende;Rekuperation kWh;Effizienz %\n"
        func n(_ v: Double?, _ d: Int = 1) -> String { v.map { String(format: "%.\(d)f", $0).replacingOccurrences(of: ".", with: ",") } ?? "" }
        for t in trips.reversed() {
            s += [f.string(from: t.start), f.string(from: t.end), n(t.km), n(t.kWh, 2), n(t.avgCons), n(t.avgSpeed, 0), n(t.maxSpeed, 0),
                  n(t.socStart, 0), n(t.socEnd, 0), n(t.regenKWh, 2), t.effAvg.map(String.init) ?? ""].joined(separator: ";") + "\n"
        }
        return s
    }
}

struct TripsView: View {
    @EnvironmentObject var obd: OBDSession
    @ObservedObject var store: TripStore
    @State private var confirmClear = false

    private static let dayFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EE d. MMM, HH:mm"; return f }()
    private func dur(_ s: TimeInterval) -> String { let m = Int(s / 60); return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min" }

    private var recent: [TripRecord] { Array(store.trips.prefix(20).reversed()) }
    private var totals: (km: Double, kWh: Double, n: Int) {
        let d = Date().addingTimeInterval(-30 * 86400)
        let t = store.trips.filter { $0.start > d }
        return (t.reduce(0) { $0 + $1.km }, t.reduce(0) { $0 + $1.kWh }, t.count)
    }

    var body: some View {
        NavigationStack {
            List {
                let tot = totals
                Section("Letzte 30 Tage") {
                    HStack {
                        stat("\(tot.n)", "Fahrten"); stat(fmt(tot.km, 0), "km")
                        stat(tot.km >= 1 ? fmt(tot.kWh / tot.km * 100, 1) : "–", "kWh/100 km")
                    }
                }
                if obd.tripKm >= 0.1 {
                    Section("Laufende Fahrt") {
                        HStack {
                            stat(fmt(obd.tripKm, 1), "km"); stat(fmt(obd.tripAvg, 1), "kWh/100 km"); stat(fmt(obd.tripKWh, 1), "kWh")
                        }
                        Button("Fahrt beenden und speichern") { obd.finishTrip() }
                    }
                }
                if recent.count >= 2 {
                    Section("Verbrauch der letzten Fahrten (kWh/100 km)") {
                        let vals = recent.compactMap { $0.avgCons }
                        let top = max(30.0, (vals.max() ?? 0) * 1.15)
                        let avg = tot.km >= 1 ? tot.kWh / tot.km * 100 : nil
                        let step = top > 60 ? 20.0 : 10.0
                        let ticks = Array(stride(from: 0.0, through: top, by: step))
                        GeometryReader { g in
                            let w = g.size.width - 34
                            let h = g.size.height
                            ZStack(alignment: .topLeading) {
                                ForEach(ticks, id: \.self) { v in
                                    let y = h * CGFloat(1 - v / top)
                                    Rectangle().fill(Color.white.opacity(v == 0 ? 0.35 : 0.12)).frame(width: w, height: 1).offset(y: y)
                                    Text("\(Int(v))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                        .frame(width: 30, alignment: .leading).offset(x: w + 4, y: y - 7)
                                }
                                HStack(alignment: .bottom, spacing: 4) {
                                    ForEach(Array(recent.enumerated()), id: \.element.id) { _, t in
                                        let c = t.avgCons ?? 0
                                        RoundedRectangle(cornerRadius: 3).fill(Color.green)
                                            .frame(maxWidth: 40, minHeight: 2, maxHeight: max(2, h * CGFloat(c / top)))
                                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                    }
                                }
                                .frame(width: w, height: h)
                                if let avg {
                                    Rectangle().fill(Color.white.opacity(0.7)).frame(width: w, height: 1)
                                        .offset(y: h * CGFloat(1 - avg / top))
                                }
                            }
                        }
                        .frame(height: 140)
                        if let avg { Text("Ø \(fmt(avg, 1)) kWh/100 km (weiße Linie)").font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                Section("Fahrten") {
                    if store.trips.isEmpty { Text("Noch keine Fahrt gespeichert. Eine Fahrt endet nach dem Laden, nach längerer Funkstille des Adapters oder mit „Fahrt beenden“.").font(.footnote).foregroundStyle(.secondary) }
                    ForEach(store.trips) { t in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(Self.dayFmt.string(from: t.start)).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(t.avgCons.map { fmt($0, 1) + " kWh/100 km" } ?? "–").font(.subheadline.monospacedDigit()).foregroundStyle(.green)
                            }
                            Text(["\(fmt(t.km, 1)) km", dur(t.duration), t.avgSpeed.map { "Ø \(fmt($0, 0)) km/h" }, "max \(fmt(t.maxSpeed, 0))"].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            Text(["\(fmt(t.socStart, 0)) → \(fmt(t.socEnd, 0)) %", "\(fmt(t.kWh, 1)) kWh", t.regenKWh >= 0.05 ? "Rekup. \(fmt(t.regenKWh, 1)) kWh" : nil, t.effAvg.map { "Effizienz \($0) %" }].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { idx in store.remove(Set(idx.map { store.trips[$0].id })) }
                }
                if !store.trips.isEmpty {
                    Section {
                        ShareLink("Als CSV exportieren", item: store.csv)
                        Button("Alle Fahrten löschen", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .navigationTitle("Fahrten")
            .confirmationDialog("Alle gespeicherten Fahrten löschen?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { store.removeAll() }
            }
        }
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.title3.weight(.bold).monospacedDigit())
            Text(l).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}
