import Foundation
import SwiftUI
import Combine

// MARK: - Daten

/// Eine Reise fasst mehrere Fahrten (Etappen) eines Zeitraums zusammen. Gespeichert werden nur Name, Zeitraum und abgewählte Fahrten – keine Ortsdaten.
struct Journey: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name = ""
    var from = Date()
    var to: Date?                    // nil = läuft noch
    var excluded: Set<UUID> = []

    enum CodingKeys: String, CodingKey { case id, name, from, to, excluded }

    var isOpen: Bool { to == nil }
    var displayName: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Reise vom " + journeyShortFmt.string(from: from) : n
    }
    /// Zeitraum laut Etappen: Beginn der ersten bis Ende der letzten (ohne Etappen: die eingestellten Daten)
    func rangeText(_ legs: [TripRecord]) -> String {
        let start = legs.first?.start ?? from
        guard let t = to else { return "seit " + journeyStartFmt.string(from: start) }
        return journeyRangeFmt.string(from: start, to: max(start, legs.last?.end ?? t))
    }
    /// Die Datumsauswahl arbeitet minutengenau: „Von 08:00“ gilt ab 08:00:00, „Bis 18:30“ bis einschließlich 18:30:59
    /// (sonst fällt z. B. eine Fahrt um 23:59:30 heraus, wenn die Auswahl die Sekunden auf 0 setzt).
    func inRange(_ t: TripRecord) -> Bool { t.start >= Journey.minute(from) && (to.map { t.start < Journey.minute($0).addingTimeInterval(60) } ?? true) }
    static func minute(_ d: Date) -> Date { Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60) }
    func contains(_ t: TripRecord) -> Bool { inRange(t) && !excluded.contains(t.id) }
    /// Etappen, älteste zuerst
    func legs(in trips: [TripRecord]) -> [TripRecord] { trips.filter { contains($0) }.sorted { $0.start < $1.start } }
    /// Abgewählte Fahrten im Zeitraum (zählen beim Kilometerstand-Abgleich nicht als „nicht aufgezeichnet“)
    func skipped(in trips: [TripRecord]) -> [TripRecord] { trips.filter { inRange($0) && excluded.contains($0.id) } }
}

extension Journey {
    /// Tolerantes Laden: fehlende oder kaputte Felder bekommen Standardwerte
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        from = (try? c.decode(Date.self, forKey: .from)) ?? Date()
        to = (try? c.decodeIfPresent(Date.self, forKey: .to)) ?? nil
        excluded = (try? c.decode(Set<UUID>.self, forKey: .excluded)) ?? []
    }
}

/// Navigationsziel (eigener Typ, weil `UUID` schon für die Fahrten belegt ist)
struct JourneyRef: Hashable { let id: UUID }

struct JourneyDraft: Identifiable {
    let id = UUID()
    var journey: Journey
    let isNew: Bool
}

private let journeyShortFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "d. MMM"; return f }()
private let journeyStartFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateStyle = .medium; f.timeStyle = .short; return f }()
private let journeyTimeFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "HH:mm"; return f }()
private let journeyRangeFmt: DateIntervalFormatter = { let f = DateIntervalFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateStyle = .medium; f.timeStyle = .short; return f }()

// MARK: - Speicher

@MainActor
final class JourneyStore: ObservableObject {
    @Published private(set) var journeys: [Journey] = []     // neueste zuerst
    private var isDemo = false
    private let url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("journeys.json")

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo-trips") {
            isDemo = true
            journeys = [JourneyDemo.journey]      // nie speichern
            return
        }
        #endif
        if let d = try? Data(contentsOf: url) {
            if var list = try? JSONDecoder().decode([Journey].self, from: d) {
                for i in list.indices { if let t = list[i].to, t < list[i].from { list[i].to = list[i].from } }
                journeys = list.sorted { $0.from > $1.from }
            }
            else { try? d.write(to: url.deletingLastPathComponent().appendingPathComponent("journeys.corrupt.json"), options: .atomic) }
        }
    }

    func upsert(_ j: Journey) {
        var list = journeys
        if let i = list.firstIndex(where: { $0.id == j.id }) { list[i] = j } else { list.append(j) }
        journeys = list.sorted { $0.from > $1.from }
        save()
    }
    func remove(_ id: UUID) { journeys.removeAll { $0.id == id }; save() }
    private func save() {
        guard !isDemo else { return }
        if let d = try? JSONEncoder().encode(journeys) { try? d.write(to: url, options: .atomic) }
    }

    /// Vorbelegung: die letzte zusammenhängende Fahrtenkette (Pausen unter 14 h, höchstens 14 Tage zurück)
    nonisolated static func suggestion(trips: [TripRecord]) -> Journey {
        let cal = Calendar.current
        let sorted = trips.sorted { $0.start > $1.start }
        guard let newest = sorted.first else { return Journey(from: cal.startOfDay(for: Date())) }
        var oldest = newest
        for t in sorted.dropFirst() {
            // Übernachtung: bis 36 h Pause zählt noch dazu, wenn an dem Tag weit gefahren wurde (nicht beim täglichen Pendeln)
            let pause = oldest.start.timeIntervalSince(t.end)
            let dayKm = sorted.filter { cal.isDate($0.start, inSameDayAs: t.start) }.reduce(0.0) { $0 + $1.km }
            guard pause < 14 * 3600 || (pause < 36 * 3600 && dayKm >= 150), newest.start.timeIntervalSince(t.start) <= 14 * 86400 else { break }
            oldest = t
        }
        // Start = Beginn der ersten Etappe, Ende = Ende der letzten (im Dialog änderbar, auch „läuft noch“)
        var j = Journey(from: oldest.start)
        j.to = newest.end
        return j
    }
}

// MARK: - Auswertung

enum JourneyEvent: Identifiable {
    case leg(Int, TripRecord)
    case charge(ChargeRecord)
    case pause(Int, TimeInterval)

    var id: String {
        switch self {
        case .leg(_, let t): return "l" + t.id.uuidString
        case .charge(let c): return "c" + c.id.uuidString
        case .pause(let i, _): return "p\(i)"
        }
    }
    var start: Date {
        switch self {
        case .leg(_, let t): return t.start
        case .charge(let c): return c.start
        case .pause: return .distantPast
        }
    }
    var end: Date {
        switch self {
        case .leg(_, let t): return t.end
        case .charge(let c): return c.end
        case .pause: return .distantPast
        }
    }
}

/// Reine Auswertung einer Reise. `legs` älteste zuerst.
struct JourneyStats {
    let legs: [TripRecord]
    let charges: [ChargeRecord]
    let chargeStats: ChargeStats
    private(set) var n = 0
    private(set) var km = 0.0
    private(set) var kWh = 0.0
    private(set) var regenKWh = 0.0
    private(set) var avgCons: Double?
    private(set) var regenShare: Double?
    private(set) var start: Date?
    private(set) var end: Date?
    private(set) var travelSec = 0.0
    private(set) var driveSec = 0.0
    private(set) var movingSec = 0.0
    private(set) var chargeSec = 0.0
    private(set) var pauseSec = 0.0
    private(set) var avgSpeed: Double?
    private(set) var travelSpeed: Double?
    private(set) var maxSpeed = 0.0
    private(set) var avgOutside: Double?
    private(set) var socStart: Double?
    private(set) var socEnd: Double?
    private(set) var odoStart: Double?
    private(set) var odoEnd: Double?
    private(set) var odoKm: Double?
    private(set) var gapKm: Double?
    private(set) var timeline: [JourneyEvent] = []

    var stops: Int { charges.count }
    var peakKW: Double? { charges.map { $0.peakKW }.max() }

    init(legs: [TripRecord], allCharges: [ChargeRecord], skipped: [TripRecord] = [], nextStart: Date? = nil) {
        self.legs = legs
        var cs: [ChargeRecord] = []
        if let first = legs.first, let last = legs.last {
            // auch Laden am Ziel: bis zur nächsten Fahrt, höchstens 12 h nach der letzten Etappe
            let a = first.start, b = min(last.end.addingTimeInterval(12 * 3600), nextStart ?? .distantFuture)
            cs = allCharges.filter { $0.start >= a && $0.start <= b }.sorted { $0.start < $1.start }
        }
        charges = cs
        chargeStats = ChargeStats(cs)

        n = legs.count
        km = legs.reduce(0) { $0 + $1.km }
        kWh = legs.reduce(0) { $0 + $1.kWh }
        regenKWh = legs.reduce(0) { $0 + $1.regenKWh }
        if km >= 1 { avgCons = kWh / km * 100 }
        let gross = kWh + regenKWh
        if gross > 0.2 { regenShare = min(1, max(0, regenKWh / gross)) }

        start = legs.first?.start
        end = legs.last?.end
        if let a = start, let b = end { travelSec = max(0, b.timeIntervalSince(a)) }
        driveSec = legs.reduce(0) { $0 + $1.duration }
        movingSec = legs.reduce(0) { $0 + $1.movingSec }
        chargeSec = cs.reduce(0) { $0 + ($1.knownDuration ?? 0) }
        let lastLegEnd = legs.last?.end ?? .distantPast
        let pauseCharge = cs.filter { $0.start < lastLegEnd }.reduce(0.0) { $0 + ($1.knownDuration ?? 0) }
        var gaps = 0.0
        for (a, b) in zip(legs, legs.dropFirst()) { gaps += max(0, b.start.timeIntervalSince(a.end)) }
        pauseSec = max(0, gaps - pauseCharge)

        if movingSec > 30 { avgSpeed = km / movingSec * 3600 }
        if travelSec > 30 { travelSpeed = km / travelSec * 3600 }
        maxSpeed = legs.map { $0.maxSpeed }.max() ?? 0

        var tSum = 0.0, tSec = 0.0
        for t in legs { if let a = t.tempSum, let b = t.tempSec { tSum += a; tSec += b } }
        if tSec > 30 { avgOutside = tSum / tSec }

        socStart = legs.first?.socStart
        socEnd = legs.last?.socEnd

        if let a = legs.first?.odoStart, let b = legs.last?.odoEnd, b > a, b - a < 10000 {
            odoStart = a; odoEnd = b
            let d = b - a
            odoKm = d
            // abgewählte Fahrten zwischen erster und letzter Etappe sind aufgezeichnet, nur nicht Teil der Reise
            let skippedKm = skipped.filter { $0.start > legs[0].start && $0.start < legs[legs.count - 1].start }.reduce(0.0) { $0 + $1.km }
            let gap = d - km - skippedKm
            if gap > max(1, 0.02 * d) { gapKm = gap }
        }

        var events: [JourneyEvent] = legs.enumerated().map { JourneyEvent.leg($0.offset + 1, $0.element) }
        events += cs.map { JourneyEvent.charge($0) }
        events.sort { $0.start < $1.start }
        var line: [JourneyEvent] = []
        var lastEnd: Date?
        for (i, e) in events.enumerated() {
            if let l = lastEnd, e.start.timeIntervalSince(l) > 900 { line.append(.pause(i, e.start.timeIntervalSince(l))) }
            line.append(e)
            lastEnd = max(lastEnd ?? e.end, e.end)
        }
        timeline = line
    }

    func summaryText(name: String) -> String {
        var s: [String] = [name]
        if let a = start, let b = end { s.append(journeyRangeFmt.string(from: a, to: max(a, b))) }
        s.append("Etappen: \(n) · \(fmt(km, 0)) km · \(fmt(kWh, 1)) kWh · \(fmt(avgCons, 1)) kWh/100 km")
        if let r = regenShare { s.append("Rekuperation: \(fmt(regenKWh, 1)) kWh (\(fmt(r * 100, 0)) %)") }
        s.append("Reisezeit: \(tripDur(travelSec)) · Fahrzeit: \(tripDur(driveSec)) · Laden: \(tripDur(chargeSec))")
        s.append("Ladestopps: \(stops) · AC \(fmt(chargeStats.ac.kWh, 1)) kWh · DC \(fmt(chargeStats.dc.kWh, 1)) kWh")
        s.append("Ø \(fmt(avgSpeed, 0)) km/h · Reiseschnitt \(fmt(travelSpeed, 0)) km/h · max \(fmt(maxSpeed, 0)) km/h")
        if let t = avgOutside { s.append("Außen Ø: \(fmt(t, 1)) °C") }
        if socStart != nil || socEnd != nil { s.append("Ladestand: \(fmt(socStart, 0)) → \(fmt(socEnd, 0)) %") }
        if let a = odoStart, let b = odoEnd {
            var line = "Kilometerstand: \(fmt(a, 0)) → \(fmt(b, 0))"
            if let g = gapKm { line += " (≈ \(fmt(g, 0)) km nicht aufgezeichnet)" }
            s.append(line)
        }
        s.append("")
        for e in timeline {
            switch e {
            case .leg(let k, let t):
                s.append("Etappe \(k) · \(tripDayFmt.string(from: t.start)) · \(fmt(t.km, 0)) km · \(fmt(t.avgCons, 1)) kWh/100 km")
            case .charge(let c):
                s.append("\(c.typeLabel)-Laden · \(tripDayFmt.string(from: c.start)) · \(c.durText) · \(c.kWhText)")
            case .pause(_, let d):
                s.append("Pause " + tripDur(d))
            }
        }
        return s.joined(separator: "\n")
    }

    var csv: String {
        let f = ISO8601DateFormatter()
        func n(_ v: Double?, _ d: Int = 1) -> String { v.map { String(format: "%.\(d)f", $0).replacingOccurrences(of: ".", with: ",") } ?? "" }
        var s = "Typ;Nr;Start;Ende;km;kWh;kWh/100km;Ø km/h;Max km/h;Ladestand Start;Ladestand Ende;Art;geladen kWh;Spitze kW;Dauer min\n"
        var stop = 0
        for e in timeline {
            var row: [String] = []
            switch e {
            case .leg(let k, let t):
                row = ["Etappe", "\(k)", f.string(from: t.start), f.string(from: t.end), n(t.km), n(t.kWh, 2), n(t.avgCons), n(t.avgSpeed, 0),
                       n(t.maxSpeed, 0), n(t.socStart, 0), n(t.socEnd, 0), "", "", "", n(t.duration / 60, 0)]
            case .charge(let c):
                stop += 1
                row = ["Laden", "\(stop)", f.string(from: c.start), f.string(from: c.end), "", "", "", "", "",
                       n(c.socStart, 0), n(c.socEnd, 0), c.typeName, n(c.kWh, 2), c.peakKW > 0 ? n(c.peakKW) : "", n(c.knownDuration.map { $0 / 60 }, 0)]
            case .pause:
                continue
            }
            s += row.joined(separator: ";") + "\n"
        }
        let total: [String] = ["Gesamt", "\(self.n)", start.map { f.string(from: $0) } ?? "", end.map { f.string(from: $0) } ?? "",
                               n(km), n(kWh, 2), n(avgCons), n(avgSpeed, 0), n(maxSpeed, 0), n(socStart, 0), n(socEnd, 0), "",
                               n(chargeStats.total, 2), n(peakKW), n(travelSec / 60, 0)]
        s += total.joined(separator: ";") + "\n"
        return s
    }
}

// MARK: - Liste im Fahrten-Tab

struct JourneySection: View {
    let journeys: [Journey]
    let trips: [TripRecord]
    let avg: Double?
    let onNew: () -> Void

    var body: some View {
        Section("Reisen") {
            if journeys.isEmpty {
                Text("Fasse mehrere Fahrten zu einer Reise zusammen – z. B. die Fahrt in den Urlaub mit allen Etappen und Ladestopps.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(journeys) { j in
                NavigationLink(value: JourneyRef(id: j.id)) { row(j) }
            }
            Button { onNew() } label: { Label("Neue Reise", systemImage: "plus") }
        }
    }

    private func row(_ j: Journey) -> some View {
        let st = TripStats(j.legs(in: trips))
        let col: Color = st.avgCons.map { consColor($0, avg: avg ?? $0) } ?? .secondary
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(j.displayName).font(.subheadline.weight(.semibold))
                if j.isOpen {
                    Text("läuft").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.green.opacity(0.25), in: Capsule()).foregroundStyle(.green)
                }
            }
            Text(j.rangeText(j.legs(in: trips))).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text("\(st.n) Etappen · \(fmt(st.km, 0)) km ·").foregroundStyle(.secondary)
                Text("\(fmt(st.avgCons, 1)) kWh/100 km").foregroundStyle(col)
            }
            .font(.footnote.monospacedDigit())
        }
    }
}

// MARK: - Anlegen und Bearbeiten

struct JourneyEditView: View {
    let trips: [TripRecord]
    let onSave: (Journey) -> Void
    private let isNew: Bool
    @State private var j: Journey
    @Environment(\.dismiss) private var dismiss

    init(draft: JourneyDraft, trips: [TripRecord], onSave: @escaping (Journey) -> Void) {
        self.trips = trips
        self.onSave = onSave
        isNew = draft.isNew
        _j = State(initialValue: draft.journey)
    }

    private var inRange: [TripRecord] { trips.filter { j.inRange($0) }.sorted { $0.start < $1.start } }
    private var invalid: Bool { if let t = j.to { return t < j.from }; return false }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name, z. B. Berlin → Alpen", text: $j.name)
                    DatePicker("Von", selection: $j.from, displayedComponents: [.date, .hourAndMinute])
                    Toggle("Läuft noch", isOn: openBinding)
                    if !j.isOpen {
                        DatePicker("Bis", selection: toBinding, in: j.from..., displayedComponents: [.date, .hourAndMinute])
                    }
                    if invalid { Text("Ende liegt vor dem Start.").font(.footnote).foregroundStyle(.red) }
                } footer: {
                    if j.isOpen { Text("Neue Fahrten ab dem Start werden automatisch als Etappe hinzugefügt.") }
                }
                legSection
            }
            .navigationTitle(isNew ? "Neue Reise" : "Reise bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Sichern") { save() }.disabled(invalid) }
            }
        }
    }

    @ViewBuilder private var legSection: some View {
        let list: [TripRecord] = inRange
        let k: Int = list.filter { !j.excluded.contains($0.id) }.count
        Section("Etappen (\(k) von \(list.count))") {
            if list.isEmpty {
                Text("Im gewählten Zeitraum gibt es keine gespeicherten Fahrten.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(list) { t in
                Toggle(isOn: includedBinding(t.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tripDayFmt.string(from: t.start)).font(.subheadline)
                        Text("\(fmt(t.km, 1)) km · \(fmt(t.avgCons, 1)) kWh/100 km").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var openBinding: Binding<Bool> {
        Binding(get: { j.to == nil }, set: { open in
            if open { j.to = nil; return }
            let last: Date? = trips.filter { $0.start >= Journey.minute(j.from) && !j.excluded.contains($0.id) }.max { $0.start < $1.start }?.end
            j.to = max(j.from, last ?? Date())
        })
    }
    private var toBinding: Binding<Date> { Binding(get: { j.to ?? Date() }, set: { j.to = $0 }) }
    private func includedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { !j.excluded.contains(id) }, set: { on in
            if on { j.excluded.remove(id) } else { j.excluded.insert(id) }
        })
    }
    private func save() {
        var out = j
        out.excluded = j.excluded.intersection(Set(inRange.map { $0.id }))
        onSave(out)
        dismiss()
    }
}

// MARK: - Auswertung einer Reise

struct JourneyDetailView: View {
    let id: UUID
    let obd: OBDSession                  // ohne Beobachtung, siehe TripsView
    @ObservedObject var journeys: JourneyStore
    @ObservedObject var trips: TripStore
    @ObservedObject var charges: ChargeStore
    @State private var selected: UUID?
    @State private var draft: JourneyDraft?
    @State private var confirmDelete = false
    @State private var liveKm10 = 0
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    init(id: UUID, obd: OBDSession) {
        self.id = id
        self.obd = obd
        self.journeys = obd.journeys
        self.trips = obd.trips
        self.charges = obd.charges
    }

    var body: some View {
        Group {
            if let j = journeys.journeys.first(where: { $0.id == id }) {
                content(j)
            } else {
                Text("Reise nicht gefunden.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Reise")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ j: Journey) -> some View {
        let legs: [TripRecord] = j.legs(in: trips.trips)
        let lastEnd: Date = legs.last?.end ?? .distantFuture
        let next: Date? = trips.trips.map { $0.start }.filter { $0 >= lastEnd }.min()
        let st = JourneyStats(legs: legs, allCharges: charges.charges, skipped: j.skipped(in: trips.trips), nextStart: next)
        let avg: Double? = TripStats(trips.trips).avgCons
        let from: Date = Journey.minute(j.from)
        let until: Date? = j.to.map { Journey.minute($0).addingTimeInterval(60) }
        #if DEBUG
        let skip: Int = { let a = ProcessInfo.processInfo.arguments; if let i = a.firstIndex(of: "-skip"), i + 1 < a.count { return Int(a[i + 1]) ?? 0 }; return 0 }()
        #else
        let skip = 0
        #endif
        return List {
            if skip < 1 { headerSection(j, st, avg) }
            liveSection(j)
            if skip < 2 { energySection(st, avg) }
            if skip < 3 { timeSection(st) }
            if skip < 4 { chargeSection(st) }
            if skip < 5 { stateSection(st) }
            if skip < 6 { chartSection(st) }
            if skip < 7 { timelineSection(j, st) }
            actionSection(j, st)
        }
        .onReceive(obd.$cur.map { (t: TripRecord) -> Int in (t.start >= from && (until.map { t.start < $0 } ?? true)) ? Int((t.km * 10).rounded()) : 0 }.removeDuplicates()) { liveKm10 = $0 }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("Bearbeiten") { draft = JourneyDraft(journey: j, isNew: false) } }
        }
        .sheet(item: $draft) { d in
            JourneyEditView(draft: d, trips: trips.trips) { journeys.upsert($0) }
        }
        .confirmationDialog("Reise löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Reise löschen", role: .destructive) { dismiss(); journeys.remove(id) }
        } message: {
            Text("Die Fahrten bleiben erhalten.")
        }
    }

    private func headerSection(_ j: Journey, _ st: JourneyStats, _ avg: Double?) -> some View {
        let col: Color = st.avgCons.map { consColor($0, avg: avg ?? $0) } ?? .secondary
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(j.displayName).font(.title2.weight(.bold))
                HStack {
                    Text(j.rangeText(j.legs(in: trips.trips))).font(.subheadline).foregroundStyle(.secondary)
                    if j.isOpen {
                        Text("läuft noch").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.green.opacity(0.25), in: Capsule()).foregroundStyle(.green)
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(fmt(st.avgCons, 1)).font(.system(size: 44, weight: .bold, design: .rounded)).foregroundStyle(col)
                    Text("kWh/100 km").font(.subheadline).foregroundStyle(.secondary)
                }
                if let c = st.avgCons, let a = avg, a > 0 {
                    let r: Double = c / a - 1
                    Text("\(fmt(abs(r) * 100, 0)) % \(r <= 0 ? "besser" : "schlechter") als Ø aller Fahrten")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func liveSection(_ j: Journey) -> some View {
        if (j.to.map { $0 >= Date() } ?? true) && liveKm10 >= 1 {
            Section {
                Text("Laufende Fahrt: \(fmt(Double(liveKm10) / 10, 1)) km – wird nach dem Speichern als Etappe gezählt (noch nicht in den Summen).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func energySection(_ st: JourneyStats, _ avg: Double?) -> some View {
        let col: Color = st.avgCons.map { consColor($0, avg: avg ?? $0) } ?? .secondary
        return Section("Strecke & Energie") {
            LazyVGrid(columns: columns, spacing: 14) {
                statTile(fmt(st.km, 0), "km", big: true)
                statTile(fmt(st.kWh, 1), "kWh netto")
                statTile(fmt(st.avgCons, 1), "kWh/100 km", color: col)
                statTile(st.regenShare.map { fmt($0 * 100, 0) + " %" } ?? "–", "Rekup.-Anteil")
                statTile(fmt(st.avgSpeed, 0), "Ø km/h")
                statTile(fmt(st.maxSpeed, 0), "max km/h")
                statTile(st.avgOutside.map { fmt($0, 1) + " °C" } ?? "–", "Außen Ø")
                statTile("\(st.n)", "Etappen")
                statTile("\(st.stops)", "Ladestopps")
            }
            .padding(.vertical, 4)
        }
    }

    private func timeSection(_ st: JourneyStats) -> some View {
        Section("Zeit") {
            LabeledContent("Reisezeit gesamt", value: tripDur(st.travelSec))
            LabeledContent("Fahrzeit", value: tripDur(st.driveSec))
            LabeledContent("davon in Bewegung", value: tripDur(st.movingSec))
            LabeledContent("Laden", value: tripDur(st.chargeSec))
            LabeledContent("Sonstige Pausen", value: tripDur(st.pauseSec))
            LabeledContent("Reiseschnitt", value: fmt(st.travelSpeed, 0) + " km/h")
        }
    }

    private func chargeSection(_ st: JourneyStats) -> some View {
        let cs: ChargeStats = st.chargeStats
        return Section("Laden") {
            if st.charges.isEmpty {
                Text("Für diese Reise wurde kein Ladevorgang aufgezeichnet.").font(.footnote).foregroundStyle(.secondary)
            } else {
                LabeledContent {
                    Text("\(fmt(cs.ac.kWh, 1)) kWh (\(cs.ac.n)×)")
                } label: {
                    Label("AC", systemImage: "powerplug.fill").foregroundStyle(Color.chargeAC)
                }
                LabeledContent {
                    Text("\(fmt(cs.dc.kWh, 1)) kWh (\(cs.dc.n)×)")
                } label: {
                    Label("DC", systemImage: "bolt.fill").foregroundStyle(Color.chargeDC)
                }
                LabeledContent("Geladen gesamt", value: fmt(cs.total, 1) + " kWh")
                LabeledContent("Höchste Leistung", value: (st.peakKW ?? 0) > 0 ? "max " + fmt(st.peakKW, 0) + " kW" : "–")
            }
        }
    }

    private func stateSection(_ st: JourneyStats) -> some View {
        Section("Ladestand & Kilometerstand") {
            LabeledContent("Ladestand", value: "\(fmt(st.socStart, 0)) → \(fmt(st.socEnd, 0)) %")
            if let a = st.odoStart, let b = st.odoEnd, let d = st.odoKm {
                LabeledContent("Kilometerstand", value: "\(fmt(a, 0)) → \(fmt(b, 0)) (\(fmt(d, 0)) km)")
                if let g = st.gapKm {
                    Text("davon ≈ \(fmt(g, 0)) km nicht aufgezeichnet (z. B. Fahrten ohne Adapter; nicht in Verbrauch und Zeiten enthalten)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func chartSection(_ st: JourneyStats) -> some View {
        let withCons: [TripRecord] = st.legs.filter { $0.avgCons != nil }
        if withCons.count >= 2 {
            let numbers: [UUID: Int] = Dictionary(st.legs.enumerated().map { ($0.element.id, $0.offset + 1) }, uniquingKeysWith: { a, _ in a })
            Section("Verbrauch je Etappe") {
                TripBarChart(trips: withCons, avg: st.avgCons, selected: $selected, axisLabel: { _, t in "E\(numbers[t.id] ?? 0)" })
                if let leg = withCons.first(where: { $0.id == selected }) {
                    NavigationLink(value: leg.id) {
                        HStack {
                            Text("Etappe \(numbers[leg.id] ?? 0)").font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(fmt(leg.km, 1)) km · \(fmt(leg.avgCons, 1)) kWh/100 km")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("Balken antippen für Details").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func timelineSection(_ j: Journey, _ st: JourneyStats) -> some View {
        let latest: Date = max(st.end ?? j.from, st.charges.last?.end ?? j.from)
        let multiDay: Bool = !Calendar.current.isDate(st.start ?? j.from, inSameDayAs: latest)
        return Section("Ablauf") {
            if st.legs.isEmpty {
                Text(j.isOpen ? "Noch keine Etappe. Neue Fahrten ab \(tripDayFmt.string(from: j.from)) werden automatisch hinzugefügt." : "Keine Fahrten im Zeitraum.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(st.timeline) { e in eventRow(e, multiDay: multiDay) }
        }
    }

    @ViewBuilder private func eventRow(_ e: JourneyEvent, multiDay: Bool) -> some View {
        switch e {
        case .leg(let k, let t):
            NavigationLink(value: t.id) { legRow(k, t, multiDay: multiDay) }
        case .charge(let c):
            NavigationLink { ChargeDetailView(c: c) } label: { chargeRow(c, multiDay: multiDay) }
        case .pause(_, let d):
            Label("Pause " + tripDur(d), systemImage: d > 6 * 3600 ? "moon.zzz" : "pause.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func time(_ d: Date, _ multiDay: Bool) -> String { (multiDay ? tripDayFmt : journeyTimeFmt).string(from: d) }

    private func legRow(_ k: Int, _ t: TripRecord, multiDay: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "car.fill").foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Etappe \(k) · \(time(t.start, multiDay))–\(journeyTimeFmt.string(from: t.end))").font(.subheadline.weight(.semibold))
                Text("\(fmt(t.km, 0)) km · \(fmt(t.avgCons, 1)) kWh/100 km · Ø \(fmt(t.avgSpeed, 0)) km/h · SoC \(fmt(t.socStart, 0)) → \(fmt(t.socEnd, 0)) %")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func chargeRow(_ c: ChargeRecord, multiDay: Bool) -> some View {
        let col: Color = c.isDC ? .chargeDC : .chargeAC
        return HStack(spacing: 10) {
            Image(systemName: c.isDC ? "bolt.fill" : "powerplug.fill").foregroundStyle(col).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(c.typeLabel)-Laden · \(time(c.start, multiDay)) · \(c.durText)").font(.subheadline.weight(.semibold)).foregroundStyle(col)
                Text("SoC \(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) % · \(c.kWhText) · \(c.peakText)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func actionSection(_ j: Journey, _ st: JourneyStats) -> some View {
        Section {
            ShareLink("Zusammenfassung teilen", item: st.summaryText(name: j.displayName))
            ShareLink("Als CSV exportieren", item: CSVFile(name: "Reise " + j.displayName, text: st.csv), preview: SharePreview("Reise.csv"))
            Button("Bearbeiten") { draft = JourneyDraft(journey: j, isNew: false) }
            Button("Reise löschen", role: .destructive) { confirmDelete = true }
        } footer: {
            Text("Beim Löschen bleiben die Fahrten erhalten.")
        }
    }
}

// MARK: - Demo (nur Debug, Startargumente -demo-trips / -journey-detail)

#if DEBUG
enum JourneyDemo {
    static let id = UUID(uuidString: "6A0E1C2B-0000-4000-8000-00000000A001")!
    static let day: Date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-10 * 86400)
    static var window: ClosedRange<Date> { day...day.addingTimeInterval(86399) }
    static var journey: Journey { Journey(id: id, name: "Berlin → Alpen", from: day, to: day.addingTimeInterval(86399)) }

    private static func at(_ h: Int, _ m: Int) -> Date { day.addingTimeInterval(Double(h * 3600 + m * 60)) }
    private static func uuid(_ s: String) -> UUID { UUID(uuidString: "6A0E1C2B-0000-4000-8000-00000000" + s)! }

    private static func leg(_ no: String, _ start: Date, _ end: Date, km: Double, cons: Double, vmax: Double, soc: (Double, Double), temp: Double) -> TripRecord {
        var t = TripRecord()
        t.id = uuid(no)
        t.start = start; t.end = end
        t.km = km; t.kWh = km * cons / 100
        t.regenKWh = t.kWh * 0.11
        t.movingSec = end.timeIntervalSince(start) * 0.94
        t.maxSpeed = vmax
        t.socStart = soc.0; t.socEnd = soc.1
        t.effN = 500; t.effSum = 500 * 82
        t.tempSum = temp * t.movingSec; t.tempSec = t.movingSec
        t.roadSec = ["stadt": t.movingSec * 0.05, "land": t.movingSec * 0.12, "ab": t.movingSec * 0.83]
        return t
    }

    static func legs() -> [TripRecord] {
        var l: [TripRecord] = [
            leg("A101", at(6, 10), at(8, 25), km: 215, cons: 21.4, vmax: 150, soc: (96, 36), temp: 3),
            leg("A102", at(9, 0), at(11, 5), km: 205, cons: 20.1, vmax: 145, soc: (80, 27), temp: 5),
            leg("A103", at(11, 55), at(14, 0), km: 190, cons: 19.6, vmax: 140, soc: (78, 30), temp: 6),
            leg("A104", at(14, 50), at(16, 45), km: 140, cons: 22.8, vmax: 130, soc: (75, 34), temp: -1)
        ]
        l[0].odoStart = 48210
        l[3].odoEnd = 48982
        return l
    }

    private static func charge(_ no: String, _ start: Date, _ end: Date, soc: (Double, Double), kWh: Double, peak: Double) -> ChargeRecord {
        var c = ChargeRecord()
        c.id = uuid(no)
        c.start = start; c.end = end
        c.socStart = soc.0; c.socEnd = soc.1
        c.kWh = kWh; c.peakKW = peak
        c.tempStart = 14; c.tempMax = 27
        let steps = 25
        var curve: [[Double]] = []
        for i in 0...steps {
            let s: Double = soc.0 + (soc.1 - soc.0) * Double(i) / Double(steps)
            let f: Double = s < 55 ? 1.0 : max(0.18, 1 - (s - 55) / 55)
            curve.append([s, peak * f])
        }
        c.curve = curve
        return c
    }

    static func charges() -> [ChargeRecord] {
        [
            charge("A201", at(8, 30), at(8, 55), soc: (34, 80), kWh: 36, peak: 175),
            charge("A202", at(11, 15), at(11, 42), soc: (27, 78), kWh: 40, peak: 182),
            charge("A203", at(14, 10), at(14, 37), soc: (30, 75), kWh: 36, peak: 168)
        ]
    }
}

struct JourneyDebugRoot: View {
    let obd: OBDSession
    var body: some View {
        NavigationStack {
            JourneyDetailView(id: JourneyDemo.id, obd: obd)
                .navigationDestination(for: UUID.self) { id in
                    if let t = obd.trips.trips.first(where: { $0.id == id }) {
                        TripDetailView(t: t, avg: TripStats(obd.trips.trips).avgCons)
                    }
                }
        }
    }
}
#endif
