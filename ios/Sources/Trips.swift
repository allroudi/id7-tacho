import Foundation
import SwiftUI
import Combine
import UniformTypeIdentifiers

// MARK: - Daten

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
    var odoStart: Double?            // Kilometerstand laut Auto am Start (nur im Stand gemessen)
    var odoEnd: Double?
    var kmIntegrated: Double?        // aus dem Tempo aufsummierte Strecke, falls per Kilometerstand korrigiert
    var kmCorrected: Bool?
    var tempSum: Double?             // Außentemperatur × Sekunden (zeitgewichtet), nur während der Fahrt
    var tempSec: Double?
    var roadSec: [String: Double]?   // Sekunden je Straßentyp: "stadt", "land", "ab" (optional → alte Fahrten laden weiter)

    /// Gleicht die aufsummierte Strecke mit dem Kilometerstand ab. Weicht sie um mehr als die Anzeige-Rundung ab (Lücken in der
    /// Datenabfrage oder Tempo-Abweichung), gilt der Kilometerstand; bei Lücken werden die Energiesummen im gleichen Verhältnis hochgerechnet.
    mutating func reconcileWithOdometer() {
        guard let a = odoStart, let b = odoEnd, b > a, b - a < 3000 else { return }
        let d = b - a
        guard abs(d - km) > 1.0 + 0.03 * km else { return }
        kmIntegrated = km
        if km > 0.3, d > km, d / km < 3 { let f = d / km; kWh *= f; regenKWh *= f; movingSec *= f }
        km = d
        kmCorrected = true
    }

    /// Eine Fahrt, die viel länger dauert als sie gefahren wurde (Start war der Zeitpunkt der vorigen Fahrt), bekommt einen plausiblen Start:
    /// Ende minus Fahrzeit mit etwas Reserve für Stopps.
    mutating func repairStart() {
        guard movingSec > 60, duration > max(movingSec * 2.5, movingSec + 900) else { return }
        start = end.addingTimeInterval(-movingSec * 1.1)
    }

    var avgCons: Double? { km >= 0.5 ? kWh / km * 100 : nil }
    /// Ø-Außentemperatur der Fahrt in °C
    var avgOutside: Double? { if let a = tempSum, let b = tempSec, b > 30 { return a / b }; return nil }
    var avgSpeed: Double? { movingSec > 30 ? km / movingSec * 3600 : nil }
    var effAvg: Int? { effN > 10 ? Int((effSum / Double(effN)).rounded()) : nil }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    /// Anteil der zurückgewonnenen Energie an der insgesamt verbrauchten (0…1)
    var regenShare: Double? {
        let d = kWh + regenKWh
        return d > 0.2 ? min(1, max(0, regenKWh / d)) : nil
    }
    /// Verbrauchte Prozentpunkte Ladestand
    var socUsed: Double? {
        if let a = socStart, let b = socEnd { return a - b }
        return nil
    }
}

extension Road {
    /// Schlüssel in TripRecord.roadSec
    var tripKey: String { switch self { case .stadt: return "stadt"; case .land: return "land"; case .bahn: return "ab" } }
}

enum TripRange: String, CaseIterable, Identifiable {
    case d7 = "7 Tage"
    case d30 = "30 Tage"
    case all = "Alle"

    var id: String { rawValue }
    var since: Date? {
        switch self {
        case .d7: return Date().addingTimeInterval(-7 * 86400)
        case .d30: return Date().addingTimeInterval(-30 * 86400)
        case .all: return nil
        }
    }
}

/// Reine Auswertung einer Fahrtenliste.
struct TripStats {
    private(set) var n = 0
    private(set) var km = 0.0
    private(set) var kWh = 0.0
    private(set) var regenKWh = 0.0
    private(set) var avgCons: Double?
    private(set) var regenShare: Double?
    private(set) var effAvg: Double?
    private(set) var best: TripRecord?
    private(set) var worst: TripRecord?
    private(set) var longest: TripRecord?
    private(set) var fastest: TripRecord?
    private(set) var weekdayCons: [Double?] = Array(repeating: nil, count: 7)   // Mo … So
    private(set) var hourBuckets: [Double?] = Array(repeating: nil, count: 4)   // Nacht, Morgen, Tag, Abend
    private(set) var streak = 0

    init(_ trips: [TripRecord]) {
        let ts = trips.sorted { $0.start > $1.start }
        n = ts.count
        km = ts.reduce(0) { $0 + $1.km }
        kWh = ts.reduce(0) { $0 + $1.kWh }
        regenKWh = ts.reduce(0) { $0 + $1.regenKWh }
        if km >= 1 { avgCons = kWh / km * 100 }
        let gross = kWh + regenKWh
        if gross > 0.2 { regenShare = min(1, max(0, regenKWh / gross)) }
        let effN = ts.reduce(0) { $0 + $1.effN }
        if effN > 10 { effAvg = ts.reduce(0) { $0 + $1.effSum } / Double(effN) }

        let long = ts.filter { $0.km >= 5 && $0.avgCons != nil }
        best = long.min { ($0.avgCons ?? 0) < ($1.avgCons ?? 0) }
        worst = long.max { ($0.avgCons ?? 0) < ($1.avgCons ?? 0) }
        longest = ts.max { $0.km < $1.km }
        fastest = ts.filter { $0.avgSpeed != nil }.max { ($0.avgSpeed ?? 0) < ($1.avgSpeed ?? 0) }

        var wk = [(kWh: Double, km: Double)](repeating: (0, 0), count: 7)
        var hb = [(kWh: Double, km: Double)](repeating: (0, 0), count: 4)
        let cal = Calendar.current
        for t in ts where t.km > 0 {
            let wd = cal.component(.weekday, from: t.start)          // 1 = Sonntag
            let wi = (wd + 5) % 7                                     // 0 = Montag
            wk[wi].kWh += t.kWh; wk[wi].km += t.km
            let h = cal.component(.hour, from: t.start)
            let hi = (h < 6 || h >= 22) ? 0 : (h < 11 ? 1 : (h < 17 ? 2 : 3))
            hb[hi].kWh += t.kWh; hb[hi].km += t.km
        }
        weekdayCons = wk.map { (p: (kWh: Double, km: Double)) -> Double? in p.km >= 1 ? p.kWh / p.km * 100 : nil }
        hourBuckets = hb.map { (p: (kWh: Double, km: Double)) -> Double? in p.km >= 1 ? p.kWh / p.km * 100 : nil }

        if let a = avgCons {
            var s = 0
            for t in ts {
                guard let c = t.avgCons else { continue }
                if c < a { s += 1 } else { break }
            }
            streak = s
        }
    }

    /// Nutzbare Akkukapazität in kWh (≈): live aus Energieinhalt/SoC, sonst Median aus Fahrten mit ≥ 15 % Ladestandsänderung. Nur 60…90 kWh gelten.
    static func usableCapacity(live: Double?, soc: Double?, trips: [TripRecord]) -> Double? {
        if let e = live, let s = soc, s >= 5 {
            let c = e / s * 100
            if c.isFinite, (60.0...90.0).contains(c) { return c }
        }
        var caps: [Double] = []
        for t in trips {
            if let d = t.socUsed, d >= 15, t.kWh > 0 { caps.append(t.kWh / d * 100) }
        }
        guard !caps.isEmpty else { return nil }
        caps.sort()
        let m = caps.count / 2
        let med = caps.count % 2 == 1 ? caps[m] : (caps[m - 1] + caps[m]) / 2
        return (med.isFinite && (60.0...90.0).contains(med)) ? med : nil
    }
}

// MARK: - Speicher

@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var trips: [TripRecord] = []     // neueste zuerst
    private var isDemo = false
    private let url: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return d.appendingPathComponent("trips.json")
    }()

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sim-gap") { isDemo = true; return }
        if ProcessInfo.processInfo.arguments.contains("-demo-trips") {
            isDemo = true
            trips = Self.demoTrips()      // nie speichern
            return
        }
        #endif
        if let d = try? Data(contentsOf: url) {
            if var t = try? JSONDecoder().decode([TripRecord].self, from: d) {
                var fixed = false
                for i in t.indices { let o = t[i].start; t[i].repairStart(); if t[i].start != o { fixed = true } }
                trips = t
                if fixed { save() }
            }
            else { try? d.write(to: url.deletingLastPathComponent().appendingPathComponent("trips.corrupt.json"), options: .atomic) }  // Sicherung, falls Dekodieren scheitert
        }
    }
    func add(_ t: TripRecord) {
        trips.insert(t, at: 0)
        if trips.count > 500 { trips.removeLast(trips.count - 500) }
        save()
    }
    func remove(_ ids: Set<UUID>) { trips.removeAll { ids.contains($0.id) }; save() }
    func removeAll() { trips = []; save() }
    func filtered(_ r: TripRange) -> [TripRecord] {
        guard let s = r.since else { return trips }
        return trips.filter { $0.start >= s }
    }
    private func save() {
        guard !isDemo else { return }
        if let d = try? JSONEncoder().encode(trips) { try? d.write(to: url, options: .atomic) }
    }

    var csv: String {
        let f = ISO8601DateFormatter()
        var s = "Start;Ende;km;kWh;kWh/100km;Ø km/h;Max km/h;Ladestand Start;Ladestand Ende;Rekuperation kWh;Effizienz %;Rekup.-Anteil %;Kilometerstand Start;Kilometerstand Ende;Außentemperatur °C\n"
        func n(_ v: Double?, _ d: Int = 1) -> String { v.map { String(format: "%.\(d)f", $0).replacingOccurrences(of: ".", with: ",") } ?? "" }
        for t in trips.reversed() {
            s += [f.string(from: t.start), f.string(from: t.end), n(t.km), n(t.kWh, 2), n(t.avgCons), n(t.avgSpeed, 0), n(t.maxSpeed, 0),
                  n(t.socStart, 0), n(t.socEnd, 0), n(t.regenKWh, 2), t.effAvg.map(String.init) ?? "",
                  n(t.regenShare.map { $0 * 100 }, 0), n(t.odoStart, 0), n(t.odoEnd, 0), n(t.avgOutside, 1)].joined(separator: ";") + "\n"
        }
        return s
    }
}

// MARK: - CSV als Datei teilen

struct CSVFile: Transferable {
    let name: String
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let safe = file.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe + ".csv")
            try Data(("\u{FEFF}" + file.text).utf8).write(to: url, options: .atomic)      // BOM: Excel erkennt Umlaute
            return SentTransferredFile(url)
        }
    }
}

// MARK: - Hilfsfunktionen

/// Farbe relativ zum Ø: ≤ −10 % grün, bis Ø gelbgrün, bis +10 % gelb, bis +25 % orange, darüber rot
func consColor(_ c: Double, avg: Double) -> Color {
    guard c.isFinite, avg.isFinite, avg > 0 else { return .green }
    let r = c / avg - 1
    if r <= -0.10 { return .green }
    if r <= 0 { return Color(red: 0.62, green: 0.85, blue: 0.25) }
    if r <= 0.10 { return .yellow }
    if r <= 0.25 { return .orange }
    return .red
}

/// Akkutemperatur → Farbe (−10 °C blau … 40 °C orange)
private func tempColor(_ t: Double) -> Color {
    let x = max(0, min(1, (t + 10) / 50))
    return Color(hue: 0.60 - 0.50 * x, saturation: 0.75, brightness: 0.95)
}

func tripDur(_ s: TimeInterval) -> String {
    let m = max(0, Int(s / 60))
    return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
}

let tripDayFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EE d. MMM, HH:mm"; return f }()
let tripShortFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EE d. MMM"; return f }()
let tripAxisFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "d.M."; return f }()
let tripLongFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"; return f }()

/// Kennzahl-Kachel
func statTile(_ v: String, _ l: String, color: Color = .primary, big: Bool = false) -> some View {
    VStack(spacing: 2) {
        Text(v)
            .font((big ? Font.title2 : Font.title3).weight(.bold).monospacedDigit())
            .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        Text(l).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
}

// MARK: - Balkendiagramm (nur Shapes)

struct TripBarChart: View {
    let trips: [TripRecord]          // chronologisch, links alt → rechts neu
    let avg: Double?
    @Binding var selected: UUID?
    var axisLabel: ((Int, TripRecord) -> String?)? = nil

    var body: some View {
        let vals: [Double] = trips.map { $0.avgCons ?? 0 }
        let top: Double = max(30.0, (vals.max() ?? 0) * 1.15)
        let step: Double = top > 60 ? 20.0 : 10.0
        let ticks: [Double] = Array(stride(from: 0.0, through: top, by: step))
        let ref: Double = avg ?? ((vals.reduce(0, +)) / Double(max(1, vals.count)))
        GeometryReader { g in
            let w: CGFloat = max(10, g.size.width - 34)
            let h: CGFloat = max(10, g.size.height - 16)
            ZStack(alignment: .topLeading) {
                ForEach(ticks, id: \.self) { v in
                    let y: CGFloat = h * CGFloat(1 - v / top)
                    Rectangle().fill(Color.white.opacity(v == 0 ? 0.35 : 0.12)).frame(width: w, height: 1).offset(y: y)
                    Text("\(Int(v))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading).offset(x: w + 4, y: y - 7)
                }
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(trips) { t in
                        let c: Double = t.avgCons ?? 0
                        let bh: CGFloat = max(2, h * CGFloat(min(c, top) / top))
                        let isSel: Bool = selected == t.id
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(consColor(c, avg: ref))
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white, lineWidth: isSel ? 1.5 : 0))
                                .opacity(selected == nil || isSel ? 1 : 0.45)
                                .frame(maxWidth: 40, minHeight: 2, maxHeight: bh)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { selected = isSel ? nil : t.id }
                    }
                }
                .frame(width: w, height: h)
                if let a = avg, a.isFinite {
                    let y: CGFloat = h * CGFloat(1 - min(a, top) / top)
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: y))
                        p.addLine(to: CGPoint(x: w, y: y))
                    }
                    .stroke(Color.white.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .allowsHitTesting(false)
                }
                HStack(spacing: 3) {
                    ForEach(Array(trips.enumerated()), id: \.element.id) { i, t in
                        Color.clear.frame(maxWidth: .infinity)
                            .overlay(
                                Group {
                                    let s: String? = axisLabel != nil ? axisLabel!(i, t) : (i % 5 == 0 ? tripAxisFmt.string(from: t.start) : nil)
                                    if let s { Text(s).font(.caption2).foregroundStyle(.secondary).fixedSize() }
                                }
                            )
                    }
                }
                .frame(width: w, height: 14)
                .offset(y: h + 2)
                .allowsHitTesting(false)
            }
        }
        .frame(height: 170)
    }
}

/// Laufende Fahrt: nur dieser Abschnitt folgt den Live-Werten
private struct LiveTripSection: View {
    @EnvironmentObject var obd: OBDSession
    var body: some View {
        if obd.tripKm >= 0.1 {
            Section("Laufende Fahrt") {
                HStack {
                    statTile(fmt(obd.tripKm, 1), "km"); statTile(fmt(obd.tripAvg, 1), "kWh/100 km"); statTile(fmt(obd.tripKWh, 1), "kWh gesamt")
                }
                Button("Fahrt beenden und speichern") { obd.finishTrip() }
            }
        }
    }
}

// MARK: - Fahrtenübersicht

struct TripsView: View {
    // bewusst ohne @ObservedObject: die Auswertung soll nicht bei jedem Messwert neu rechnen
    let obd: OBDSession
    @ObservedObject var store: TripStore
    @ObservedObject var journeys: JourneyStore
    @State private var journeyDraft: JourneyDraft?
    @State private var liveEnergy: Double?
    @State private var liveSoc: Double?
    @State private var learned = 0
    @State private var confirmClear = false
    @State private var selected: UUID?
    @AppStorage("tripRange") private var range: TripRange = .d30

    private let kpiColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    init(obd: OBDSession, store: TripStore) { self.obd = obd; self.store = store; self.journeys = obd.journeys }

    var body: some View {
        NavigationStack {
            let rangeTrips = store.filtered(range)
            let st = TripStats(rangeTrips)
            let allAvg = TripStats(store.trips).avgCons
            let cap = TripStats.usableCapacity(live: liveEnergy, soc: liveSoc, trips: store.trips)
            #if DEBUG
            let skip: Int = { let a = ProcessInfo.processInfo.arguments; if let i = a.firstIndex(of: "-skip"), i + 1 < a.count { return Int(a[i + 1]) ?? 0 }; return 0 }()
            #else
            let skip = 0
            #endif
            List {
              if skip < 1 {
                Section {
                    Picker("Zeitraum", selection: $range) {
                        ForEach(TripRange.allCases) { r in Text(r.rawValue).tag(r) }
                    }
                    .pickerStyle(.segmented)
                }
              }
              LiveTripSection()
              JourneySection(journeys: journeys.journeys, trips: store.trips, avg: allAvg) {
                  journeyDraft = JourneyDraft(journey: JourneyStore.suggestion(trips: store.trips), isNew: true)
              }
              if skip < 2 { kpiSection(st, allAvg, cap) }
              if skip < 3 { chartSection(rangeTrips, st.avgCons) }
              if skip < 4 {
                if st.n >= 1 { recordsSection(st) }
              }
              if skip < 5 {
                if st.n >= 10 { patternSection(st) }
                tempSection(rangeTrips, st.avgCons)
              }
                chargeSection()
                listSection(rangeTrips, st.avgCons ?? allAvg)
                if !store.trips.isEmpty {
                    Section {
                        ShareLink("Als CSV exportieren", item: CSVFile(name: "Fahrten", text: store.csv), preview: SharePreview("Fahrten.csv"))
                        Button("Alle Fahrten löschen", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .navigationTitle("Fahrten")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { liveEnergy = obd.energyKWh; liveSoc = obd.soc }
            .onReceive(obd.$chargeLearner.map(\.points).removeDuplicates()) { learned = $0 }
            .navigationDestination(for: UUID.self) { id in
                if let t = store.trips.first(where: { $0.id == id }) {
                    TripDetailView(t: t, avg: TripStats(store.filtered(range)).avgCons ?? allAvg)
                } else {
                    Text("Fahrt nicht gefunden.").foregroundStyle(.secondary)
                }
            }
            .navigationDestination(for: JourneyRef.self) { r in JourneyDetailView(id: r.id, obd: obd) }
            .sheet(item: $journeyDraft) { d in
                JourneyEditView(draft: d, trips: store.trips) { journeys.upsert($0) }
            }
            .confirmationDialog("Alle gespeicherten Fahrten löschen?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { store.removeAll() }
            }
        }
    }

    // b) Kennzahlen
    @ViewBuilder
    private func kpiSection(_ st: TripStats, _ allAvg: Double?, _ cap: Double?) -> some View {
        Section(range.rawValue) {
            if st.n == 0 {
                Text(store.trips.isEmpty ? "Noch keine Fahrt gespeichert." : "Keine Fahrten in diesem Zeitraum.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                let consCol: Color = range == .all ? .green : (st.avgCons.map { consColor($0, avg: allAvg ?? $0) } ?? .secondary)
                LazyVGrid(columns: kpiColumns, spacing: 14) {
                    statTile("\(st.n)", "Fahrten")
                    statTile(fmt(st.km, 0), "km")
                    statTile(fmt(st.avgCons, 1), "Ø kWh/100 km", color: consCol, big: true)
                    statTile(st.regenShare.map { fmt($0 * 100, 0) + " %" } ?? "–", "Rekup.-Anteil")
                    statTile(st.effAvg.map { fmt($0, 0) + " %" } ?? "–", "Ø Effizienz")
                    if let c = cap, let a = st.avgCons, a > 0 {
                        statTile("≈ " + fmt(c / a * 100, 0), "Reichweite km")
                    }
                }
                .padding(.vertical, 4)
                if cap != nil {
                    Text("≈ geschätzt aus Energieinhalt/SoC").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    // d) Balkendiagramm
    @ViewBuilder
    private func chartSection(_ rangeTrips: [TripRecord], _ avg: Double?) -> some View {
        let ct: [TripRecord] = Array(rangeTrips.filter { $0.avgCons != nil }.prefix(30).reversed())
        if ct.count >= 2 {
            Section("Verbrauch pro Fahrt (kWh/100 km)") {
                TripBarChart(trips: ct, avg: avg, selected: $selected)
                if let sel = ct.first(where: { $0.id == selected }) {
                    NavigationLink(value: sel.id) {
                        HStack {
                            Circle().fill(consColor(sel.avgCons ?? 0, avg: avg ?? (sel.avgCons ?? 1))).frame(width: 10, height: 10)
                            Text(tripShortFmt.string(from: sel.start)).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(fmt(sel.km, 1)) km · \(fmt(sel.avgCons, 1)) kWh/100 km")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("Balken antippen für Details").font(.caption).foregroundStyle(.secondary)
                }
                if let a = avg {
                    Text("Ø \(fmt(a, 1)) kWh/100 km (gestrichelte Linie) · neueste \(ct.count) Fahrten").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    // e) Rekorde
    @ViewBuilder
    private func recordsSection(_ st: TripStats) -> some View {
        Section("Rekorde") {
            if let t = st.best { recordRow("leaf", "Sparsamste Fahrt", t, fmt(t.avgCons, 1) + " kWh/100 km") }
            if let t = st.longest { recordRow("road.lanes", "Längste Fahrt", t, fmt(t.km, 0) + " km") }
            if let t = st.fastest { recordRow("speedometer", "Schnellste Fahrt", t, "Ø " + fmt(t.avgSpeed, 0) + " km/h") }
            if let t = st.worst, t.id != st.best?.id { recordRow("flame", "Durstigste Fahrt", t, fmt(t.avgCons, 1) + " kWh/100 km") }
            if st.streak >= 2 {
                HStack {
                    Image(systemName: "star.fill").foregroundStyle(.green).frame(width: 26)
                    Text("Serie: \(st.streak) Fahrten unter Ø").font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private func recordRow(_ icon: String, _ title: String, _ t: TripRecord, _ value: String) -> some View {
        NavigationLink(value: t.id) {
            HStack {
                Image(systemName: icon).foregroundStyle(.green).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(tripShortFmt.string(from: t.start) + " · " + fmt(t.km, 1) + " km").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(value).font(.subheadline.monospacedDigit())
            }
        }
    }

    // f) Wann fährst du sparsam?
    @ViewBuilder
    private func patternSection(_ st: TripStats) -> some View {
        let ref: Double = st.avgCons ?? 20
        let days = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]
        let names = ["Nacht", "Morgen", "Tag", "Abend"]
        let icons = ["moon.stars.fill", "sunrise.fill", "sun.max.fill", "sunset.fill"]
        let dayTop: Double = max(1, (st.weekdayCons.compactMap { $0 }.max() ?? 1) * 1.1)
        Section("Wann fährst du sparsam?") {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<7, id: \.self) { i in
                    let v: Double? = st.weekdayCons[i]
                    VStack(spacing: 3) {
                        Text(v.map { fmt($0, 0) } ?? "–").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(v.map { consColor($0, avg: ref) } ?? Color.white.opacity(0.15))
                            .frame(width: 22, height: max(3, 56 * CGFloat((v ?? 0) / dayTop)))
                        Text(days[i]).font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 90, alignment: .bottom)
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    let v: Double? = st.hourBuckets[i]
                    let col: Color = v.map { consColor($0, avg: ref) } ?? Color.gray
                    VStack(spacing: 3) {
                        Image(systemName: icons[i]).font(.subheadline).foregroundStyle(col)
                        Text(v.map { fmt($0, 1) } ?? "–").font(.subheadline.weight(.bold).monospacedDigit())
                        Text(names[i]).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(col.opacity(0.18)))
                }
            }
            Text("Ø kWh/100 km nach Wochentag und Tageszeit (Start der Fahrt)").font(.caption2).foregroundStyle(.secondary)
        }
    }

    // i) Schnellladen – gelernt
    @ViewBuilder
    private func tempSection(_ rangeTrips: [TripRecord], _ avg: Double?) -> some View {
        let bands: [(String, ClosedRange<Double>)] = [("unter 0 °C", -99...(-0.01)), ("0–10 °C", 0...9.99), ("10–20 °C", 10...19.99), ("ab 20 °C", 20...99)]
        let rows: [(String, Double, Int)] = bands.compactMap { b in
            let ts = rangeTrips.filter { ($0.avgOutside.map { b.1.contains($0) } ?? false) && $0.km >= 1 }
            let km = ts.reduce(0) { $0 + $1.km }, kwh = ts.reduce(0) { $0 + $1.kWh }
            return km >= 5 ? (b.0, kwh / km * 100, ts.count) : nil
        }
        if rows.count >= 1 {
            Section("Verbrauch nach Außentemperatur") {
                ForEach(rows, id: \.0) { r in
                    HStack {
                        Circle().fill(consColor(r.1, avg: avg ?? r.1)).frame(width: 10, height: 10)
                        Text(r.0)
                        Spacer()
                        Text("\(fmt(r.1, 1)) kWh/100 km").monospacedDigit().foregroundStyle(.green)
                        Text("\(r.2)×").font(.footnote).foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                    }
                }
                Text("Nur Fahrten mit gemessener Außentemperatur, je Bereich ab 5 km.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func chargeSection() -> some View {
        let pts: [ChargeLearner.Bin] = obd.chargeLearner.bins.sorted { $0.key < $1.key }.map { $0.value }.filter { $0.n >= 10 }
        let _ = learned          // neu zeichnen, sobald ein Lernpunkt dazukommt (obd wird hier nicht beobachtet)
        if !pts.isEmpty {
            Section("Schnellladen – gelernt") {
                GeometryReader { g in
                    let left: CGFloat = 32
                    let w: CGFloat = max(10, g.size.width - left - 6)
                    let h: CGFloat = max(10, g.size.height - 16)
                    ZStack(alignment: .topLeading) {
                        ForEach([0, 50, 100, 150, 200], id: \.self) { kw in
                            let y: CGFloat = h * CGFloat(1 - Double(kw) / 200)
                            Rectangle().fill(Color.white.opacity(kw == 0 ? 0.35 : 0.12)).frame(width: w, height: 1).offset(x: left, y: y)
                            Text("\(kw)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: left - 4, alignment: .trailing).offset(x: 0, y: y - 7)
                        }
                        ForEach([0, 25, 50, 75, 100], id: \.self) { s in
                            Text("\(s)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 30).offset(x: left + w * CGFloat(s) / 100 - 15, y: h + 2)
                        }
                        ForEach(Array(pts.enumerated()), id: \.offset) { _, b in
                            let x: CGFloat = left + w * CGFloat(max(0, min(100, b.soc)) / 100)
                            let y: CGFloat = h * CGFloat(1 - max(0, min(200, b.kW)) / 200)
                            Circle().fill(tempColor(b.temp)).frame(width: 8, height: 8).offset(x: x - 4, y: y - 4)
                        }
                    }
                }
                .frame(height: 180)
                HStack(spacing: 6) {
                    Text("kalt").font(.caption2).foregroundStyle(.secondary)
                    LinearGradient(colors: [tempColor(-10), tempColor(15), tempColor(40)], startPoint: .leading, endPoint: .trailing)
                        .frame(height: 6).clipShape(Capsule())
                    Text("warm").font(.caption2).foregroundStyle(.secondary)
                }
                Text("x: Ladestand in % · y: Ladeleistung in kW · Farbe: Akkutemperatur").font(.caption2).foregroundStyle(.secondary)
                Text("Lernstand: \(pts.count) Punkte").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // g) Liste
    @ViewBuilder
    private func listSection(_ rangeTrips: [TripRecord], _ ref: Double?) -> some View {
        Section("Fahrten") {
            if store.trips.isEmpty {
                Text("Noch keine Fahrt gespeichert. Eine Fahrt endet nach dem Laden, nach längerer Funkstille des Adapters oder mit „Fahrt beenden“.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if rangeTrips.isEmpty {
                Text("Keine Fahrten in diesem Zeitraum.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(rangeTrips) { t in
                NavigationLink(value: t.id) {
                    HStack(alignment: .top, spacing: 10) {
                        Circle().fill(consColor(t.avgCons ?? 0, avg: ref ?? (t.avgCons ?? 1))).frame(width: 10, height: 10).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(tripDayFmt.string(from: t.start)).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(t.avgCons.map { fmt($0, 1) + " kWh/100 km" } ?? "–").font(.subheadline.monospacedDigit()).foregroundStyle(.green)
                            }
                            Text(["\(fmt(t.km, 1)) km", tripDur(t.duration), t.avgSpeed.map { "Ø \(fmt($0, 0)) km/h" }, "max \(fmt(t.maxSpeed, 0))", t.avgOutside.map { "\(fmt($0, 0)) °C" }].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            Text(["\(fmt(t.socStart, 0)) → \(fmt(t.socEnd, 0)) %", "\(fmt(t.kWh, 1)) kWh gesamt", t.regenKWh >= 0.05 ? "Rekup. \(fmt(t.regenKWh, 1)) kWh" : nil, t.effAvg.map { "Effizienz \($0) %" }].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onDelete { idx in store.remove(Set(idx.map { rangeTrips[$0].id })) }
        }
    }
}

// MARK: - Detailansicht

struct TripDetailView: View {
    let t: TripRecord
    let avg: Double?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                gridPanel
                regenPanel
                socPanel
                roadPanel
            }
            .padding()
        }
        .navigationTitle("Fahrt")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func panel<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private var header: some View {
        panel {
            VStack(alignment: .leading, spacing: 6) {
                Text(tripLongFmt.string(from: t.start)).font(.subheadline).foregroundStyle(.secondary)
                Text("Dauer " + tripDur(t.duration)).font(.footnote).foregroundStyle(.secondary)
                let col: Color = (t.avgCons != nil && avg != nil) ? consColor(t.avgCons ?? 0, avg: avg ?? 1) : .green
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(fmt(t.avgCons, 1))
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(col)
                    Text("kWh/100 km").font(.subheadline).foregroundStyle(.secondary)
                }
                if let c = t.avgCons, let a = avg, a > 0 {
                    let d = (c / a - 1) * 100
                    if abs(d) < 1 {
                        Text("≈ so viel wie dein Ø").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("\(fmt(abs(d), 0)) % \(d < 0 ? "besser" : "schlechter") als Ø")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(col)
                    }
                }
            }
        }
    }

    private var gridPanel: some View {
        panel {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 14) {
                statTile(fmt(t.km, 1), "km")
                statTile(fmt(t.kWh, 1), "kWh netto")
                statTile(fmt(t.regenKWh, 1), "Rekup. kWh")
                statTile(fmt(t.avgSpeed, 0), "Ø km/h")
                statTile(fmt(t.maxSpeed, 0), "max km/h")
                statTile(t.effAvg.map { "\($0) %" } ?? "–", "Effizienz")
                statTile(t.avgOutside.map { fmt($0, 0) + " °C" } ?? "–", "Außen Ø")
            }
            if let a = t.odoStart, let b = t.odoEnd {
                Divider().padding(.vertical, 4)
                HStack {
                    Text("Kilometerstand").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(fmt(a, 0)) → \(fmt(b, 0)) km").font(.subheadline.monospacedDigit())
                }
                if t.kmCorrected == true {
                    Text("Strecke und Energie per Kilometerstand korrigiert (Lücken in der Datenabfrage).").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var regenPanel: some View {
        panel {
            let share: Double = t.regenShare ?? 0
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 10)
                    Circle().trim(from: 0, to: CGFloat(max(0, min(1, share))))
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(t.regenShare.map { fmt($0 * 100, 0) + " %" } ?? "–")
                        .font(.title3.weight(.bold).monospacedDigit())
                }
                .frame(width: 92, height: 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Rekuperation").font(.subheadline.weight(.semibold))
                    Text("\(fmt(t.regenKWh, 1)) kWh zurückgewonnen von \(fmt(t.kWh + t.regenKWh, 1)) kWh verbraucht")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var socPanel: some View {
        panel {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ladestand").font(.subheadline.weight(.semibold))
                if let a = t.socStart, let b = t.socEnd, a.isFinite, b.isFinite {
                    let s = CGFloat(max(0, min(100, a)) / 100)
                    let e = CGFloat(max(0, min(100, b)) / 100)
                    let lo = min(s, e), hi = max(s, e)
                    GeometryReader { g in
                        let w = g.size.width
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.12))
                            Rectangle().fill(Color.green).frame(width: w * lo)
                            Rectangle().fill(Color.orange).frame(width: w * (hi - lo)).offset(x: w * lo)
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 14)
                    Text("Start \(fmt(a, 0)) % → Ende \(fmt(b, 0)) %  (\(fmt(a - b, 0)) % verbraucht)")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("–").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var roadPanel: some View {
        let rs: [String: Double] = t.roadSec ?? [:]
        let parts: [(String, Double, Color)] = [
            ("Stadt", rs["stadt"] ?? 0, Color.cyan),
            ("Land", rs["land"] ?? 0, Color.yellow),
            ("Autobahn", rs["ab"] ?? 0, Color.orange)
        ]
        let total: Double = parts.reduce(0) { $0 + $1.1 }
        if total > 0 {
            panel {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Straßentypen").font(.subheadline.weight(.semibold))
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { i in
                                Rectangle().fill(parts[i].2).frame(width: g.size.width * CGFloat(parts[i].1 / total))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 14)
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { i in
                            HStack(spacing: 4) {
                                Circle().fill(parts[i].2).frame(width: 8, height: 8)
                                Text("\(parts[i].0) \(fmt(parts[i].1 / total * 100, 0)) %").font(.caption.monospacedDigit())
                            }
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Demo-Daten (nur Debug, Startargument -demo-trips)

#if DEBUG
extension TripStore {
    /// 60 deterministische Fahrten über 45 Tage (eigener LCG, kein Zufall zur Laufzeit), neueste zuerst
    static func demoTrips() -> [TripRecord] {
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / 2147483648.0
        }
        let now = Date()
        let cal = Calendar.current
        let hours: [Int] = [7, 8, 12, 17, 18, 19, 22, 14, 9, 16]
        var out: [TripRecord] = []
        for i in 0..<60 {
            let daysAgo = Double(i) * 45.0 / 60.0
            let day = cal.startOfDay(for: now.addingTimeInterval(-daysAgo * 86400))
            let hour = hours[(i * 7) % hours.count]
            let minute = Int(next() * 59)
            var start = day.addingTimeInterval(Double(hour * 3600 + minute * 60))
            if start > now.addingTimeInterval(-7200) { start = start.addingTimeInterval(-86400) }

            let km = 3.0 + pow(next(), 2.2) * 177.0
            let speed: Double = km < 15 ? 25 + next() * 15 : (km < 60 ? 45 + next() * 25 : 85 + next() * 35)
            var cons = 15.0 + next() * 5.0
            if speed > 100 { cons += (speed - 100) * 0.25 }
            if speed < 35 { cons += 3 }
            cons = min(26, max(14, cons))
            let kWh = km * cons / 100
            let rs = 0.08 + next() * 0.12
            let regen = kWh / (1 - rs) * rs
            let moving = km / speed * 3600
            let used = kWh / 77.0 * 100
            let socStart = min(98.0, 25 + used + next() * 50)
            let effN = Int(km * 30) + 50
            var t = TripRecord()
            t.start = start
            t.end = start.addingTimeInterval(moving * 1.1)
            t.km = km
            t.kWh = kWh
            t.regenKWh = regen
            t.movingSec = moving
            t.maxSpeed = min(160, speed * 1.4 + 10)
            t.socStart = socStart
            t.socEnd = socStart - used
            t.effN = effN
            let tc = 4 + 12 * (1 + sin(Double(i) / 6)) / 2 + next() * 5 - cons * 0.0   // Demo: Außentemperatur
            t.tempSum = tc * moving; t.tempSec = moving
            if tc < 8 { t.kWh *= 1 + (8 - tc) * 0.012; t.regenKWh *= 1 }
            t.effSum = Double(effN) * (75 + next() * 20)
            if i % 2 == 0 {
                let f: (Double, Double, Double) = speed < 35 ? (0.75, 0.20, 0.05) : (speed < 70 ? (0.30, 0.50, 0.20) : (0.05, 0.25, 0.70))
                t.roadSec = ["stadt": moving * f.0, "land": moving * f.1, "ab": moving * f.2]
            }
            out.append(t)
        }
        out.removeAll { JourneyDemo.window.contains($0.start) }
        out += JourneyDemo.legs()
        out.sort { $0.start > $1.start }
        return out
    }
}
#endif
