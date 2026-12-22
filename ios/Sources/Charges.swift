import Foundation
import SwiftUI
import Combine

// MARK: - Datenmodell

/// Ein Ladevorgang (ohne Ortsdaten). AC/DC wird aus der Spitzenleistung erkannt: der ID.7 lädt per AC mit höchstens 11 kW.
struct ChargeRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var start = Date()
    var end = Date()
    var socStart: Double?
    var socEnd: Double?
    var kWh = 0.0              // in den Akku geladen (Leistung × Zeit)
    var peakKW = 0.0
    var tempStart: Double?
    var tempMax: Double?
    var curve: [[Double]]?     // [Ladestand %, kW] etwa alle 10 s, bei sehr langen Ladungen seltener

    // nachgetragen (optional, damit alte charges.json weiter lädt)
    var estKWh: Double?        // davon aus Energieinhalt/Ladestand berechnet
    var timeUncertain: Bool?   // Beginn/Ende nicht gesehen
    var dcHint: Bool?
    var activeSec: Double?     // Dauer zusammengeführter Teile (ohne die Pausen dazwischen)

    static let dcThreshold = 16.0
    var isDC: Bool { dcHint ?? (peakKW >= Self.dcThreshold) }
    var typeName: String { isDC ? "DC" : "AC" }
    var isEstimated: Bool { (estKWh ?? 0) > 0 }
    var kindUncertain: Bool { dcHint == nil && peakKW <= 0 }
    var duration: TimeInterval { activeSec ?? end.timeIntervalSince(start) }
    var knownDuration: TimeInterval? { timeUncertain == true ? nil : duration }
    var avgKW: Double? { knownDuration.flatMap { $0 > 60 ? kWh / ($0 / 3600) : nil } }
    var durText: String { knownDuration.map { tripDur($0) } ?? "Zeit unbekannt" }
    var typeLabel: String { kindUncertain ? "AC?" : typeName }
    var kWhText: String { (isEstimated ? "≈ " : "") + fmt(kWh, 1) + " kWh" }
    var peakText: String { peakKW > 0 ? (isEstimated ? "max ≥ " : "max ") + fmt(peakKW, 0) + " kW" : "max –" }

    /// Zwei Teile desselben Ladevorgangs (Verbindung zwischendurch weg) zusammenführen; nil = zwei Vorgänge
    static func merged(_ a: ChargeRecord, _ b: ChargeRecord, tripStarts: [Date]) -> ChargeRecord? {
        let gap = b.start.timeIntervalSince(a.end)
        guard b.start >= a.start, gap < 12 * 3600,
              !tripStarts.contains(where: { $0 > a.end.addingTimeInterval(-60) && $0 < b.start }),
              let se = a.socEnd, let ss = b.socStart, ss >= se - 2,
              a.kindUncertain || b.kindUncertain || a.isDC == b.isDC else { return nil }
        var m = a
        m.end = b.end; m.socEnd = b.socEnd ?? a.socEnd
        m.kWh += b.kWh
        if a.estKWh != nil || b.estKWh != nil { m.estKWh = (a.estKWh ?? 0) + (b.estKWh ?? 0) }
        m.activeSec = a.duration + b.duration
        m.peakKW = max(a.peakKW, b.peakKW)
        m.tempStart = a.tempStart ?? b.tempStart
        m.tempMax = [a.tempMax, b.tempMax].compactMap { $0 }.max()
        if a.timeUncertain == true || b.timeUncertain == true { m.timeUncertain = true }
        if a.dcHint == true || b.dcHint == true { m.dcHint = true }
        var cv = (a.curve ?? []) + (b.curve ?? [])
        while cv.count > 720 { cv = stride(from: 0, to: cv.count, by: 2).map { cv[$0] } }
        m.curve = cv.isEmpty ? nil : cv
        return m
    }
}

extension Color {
    static let chargeAC = Color(red: 0.25, green: 0.65, blue: 1.0)
    static let chargeDC = Color(red: 1.0, green: 0.6, blue: 0.15)
}

@MainActor
final class ChargeStore: ObservableObject {
    @Published private(set) var charges: [ChargeRecord] = []     // neueste zuerst
    private var isDemo = false
    private let url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("charges.json")

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sim-gap") { isDemo = true; return }
        if ProcessInfo.processInfo.arguments.contains("-demo-charges") {
            isDemo = true
            charges = Self.demoCharges()      // nie speichern
            return
        }
        #endif
        if let d = try? Data(contentsOf: url) {
            if let c = try? JSONDecoder().decode([ChargeRecord].self, from: d) { charges = c }
            else { try? d.write(to: url.deletingLastPathComponent().appendingPathComponent("charges.corrupt.json"), options: .atomic) }
        }
    }
    func add(_ c: ChargeRecord, tripStarts: [Date]) {
        if let last = charges.first, let m = ChargeRecord.merged(last, c, tripStarts: tripStarts) { charges[0] = m }
        else { charges.insert(c, at: 0) }
        if charges.count > 500 { charges.removeLast(charges.count - 500) }
        save()
    }
    func remove(_ ids: Set<UUID>) { charges.removeAll { ids.contains($0.id) }; save() }
    func removeAll() { charges = []; save() }
    func filtered(_ r: TripRange) -> [ChargeRecord] {
        guard let s = r.since else { return charges }
        return charges.filter { $0.start >= s }
    }
    private func save() {
        guard !isDemo else { return }
        if let d = try? JSONEncoder().encode(charges) { try? d.write(to: url, options: .atomic) }
    }
    var csv: String {
        let f = ISO8601DateFormatter()
        var s = "Start;Ende;Art;kWh;Ladestand Start;Ladestand Ende;Spitze kW;Ø kW;Dauer min;Akkutemp. Start;Akkutemp. max;davon geschätzt kWh\n"
        func n(_ v: Double?, _ d: Int = 1) -> String { v.map { String(format: "%.\(d)f", $0).replacingOccurrences(of: ".", with: ",") } ?? "" }
        for c in charges.reversed() {
            s += [f.string(from: c.start), f.string(from: c.end), c.typeName, n(c.kWh, 2), n(c.socStart), n(c.socEnd), c.peakKW > 0 ? n(c.peakKW) : "", n(c.avgKW),
                  n(c.knownDuration.map { $0 / 60 }, 0), n(c.tempStart), n(c.tempMax), n(c.estKWh, 2)].joined(separator: ";") + "\n"
        }
        return s
    }
}

// MARK: - Auswertung

struct ChargeStats {
    struct Part { var n = 0; var kWh = 0.0; var timedKWh = 0.0; var seconds = 0.0; var peak = 0.0
        var avgKW: Double? { seconds > 60 ? timedKWh / (seconds / 3600) : nil }
        mutating func add(_ c: ChargeRecord) {
            n += 1; kWh += c.kWh; peak = max(peak, c.peakKW)
            if let d = c.knownDuration { timedKWh += c.kWh; seconds += d }
        } }
    var ac = Part(), dc = Part()
    var total: Double { ac.kWh + dc.kWh }
    var dcShare: Double? { total > 0.1 ? dc.kWh / total : nil }
    var biggest: ChargeRecord?, fastest: ChargeRecord?, longest: ChargeRecord?
    init(_ cs: [ChargeRecord]) {
        for c in cs { if c.isDC { dc.add(c) } else { ac.add(c) } }
        biggest = cs.max { $0.kWh < $1.kWh }
        fastest = cs.filter { $0.peakKW > 0 }.max { $0.peakKW < $1.peakKW }
        longest = cs.filter { $0.knownDuration != nil }.max { $0.duration < $1.duration }
    }
}

// MARK: - Lücken

struct SeenAnchor: Codable { var v: Double; var t: Date; var chargeID: UUID?; var chargeKWh: Double }
struct LastSeen: Codable { var t: Date; var soc: SeenAnchor?; var energy: SeenAnchor?; var odo: Double?; var kmSinceOdo = 0.0 }

extension OBDSession {
    /// Während einer Lücke geladene Energie in kWh; nil = nicht geladen. Der Ladestand muss deutlich gestiegen sein
    /// (Rekuperation bergab, Neukalibrierung), der Energieinhalt allein genügt nie (er schwankt mit der Temperatur).
    nonisolated static func gapEnergy(socA: Double, socB: Double, eA: Double?, eB: Double?, cap: Double,
                                      measuredSoc: Double, measuredE: Double, moved: Bool?, sawCharging: Bool) -> Double? {
        let rise = socB - socA
        let need: Double
        if sawCharging { need = moved == true ? 3 : 0.9 }
        else if moved == nil { need = 5 }
        else { need = moved == true ? 8 : 3 }
        guard rise >= need else { return nil }
        let expected = rise / 100 * cap
        if let a = eA, let b = eB {
            if (0.75...1.3).contains((b - a) / expected) { let k = b - a - measuredE; return k >= 0.3 ? k : nil }
            if rise < 10 && !sawCharging { return nil }
        }
        let k = expected - measuredSoc
        return k >= 0.3 ? k : nil
    }
}

// MARK: - Erfassung (läuft in OBDSession.tick)

extension OBDSession {
    /// Erfasst Ladevorgänge: Start bei Laden (Tempo < 1, Leistung ≤ −1,5 kW), Ende nach 2 min, in denen das Auto antwortet und nicht lädt.
    /// Ohne Verbindung bleibt der Vorgang offen und wird beim nächsten Kontakt ergänzt (siehe contactTick).
    func chargeTick() {
        let now = Date(); let dt = max(0, min(3, now.timeIntervalSince(lastChargeTick))); lastChargeTick = now
        guard linkUp, !reconciling, speed != nil, power != nil else { return }
        if charging, let p = power {
            chargeIdleSince = nil
            if curCharge == nil { chargeSampleInterval = 10 }
            var c = curCharge ?? ChargeRecord(start: now, end: now, socStart: soc, tempStart: batTemp)
            let kw = -p
            c.kWh += kw * dt / 3600
            c.peakKW = max(c.peakKW, kw)
            c.end = now
            if let s = soc { c.socEnd = s }
            if let t = batTemp { c.tempMax = max(c.tempMax ?? t, t) }
            if now.timeIntervalSince(lastChargeSample) >= chargeSampleInterval, let s = soc {
                lastChargeSample = now
                var cv = c.curve ?? []
                if cv.count >= 720 {       // voll (2 h): jeden zweiten Punkt behalten, ab jetzt halb so oft messen
                    cv = stride(from: 0, to: cv.count, by: 2).map { cv[$0] }
                    chargeSampleInterval *= 2
                }
                cv.append([(s * 10).rounded() / 10, (kw * 10).rounded() / 10])
                c.curve = cv
            }
            curCharge = c
        } else if curCharge != nil {
            chargeIdleLast = now
            if chargeIdleSince == nil { chargeIdleSince = now }
            if now.timeIntervalSince(chargeIdleSince!) > 120 { finishCharge() }
        }
    }
    func finishCharge() {
        guard let c = curCharge else { return }
        curCharge = nil; chargeIdleSince = nil
        if !simulating { UserDefaults.standard.removeObject(forKey: "id7curCharge") }
        guard c.kWh >= 0.3, c.duration >= 120 || c.isEstimated else { return }
        carryMeasured(c)
        charges.add(c, tripStarts: trips.trips.map { $0.start } + (cur.km >= 0.5 ? [cur.start] : []))
        sendChargeToHA(c)          // nur diesen Teil senden, damit die Summen in Home Assistant stimmen
    }
    func saveCharge() {
        guard !simulating else { return }
        if let c = curCharge, let d = try? JSONEncoder().encode(c) { UserDefaults.standard.set(d, forKey: "id7curCharge") }
    }
    static func loadCurCharge() -> ChargeRecord? { load("id7curCharge") }
    func sendChargeToHA(_ c: ChargeRecord) {
        guard haURL != nil else { return }
        var d: [String: Any] = ["type": "charge", "id": c.id.uuidString, "charge": c.typeName, "start": ISO8601DateFormatter().string(from: c.start),
                                "kWh": (c.kWh * 100).rounded() / 100]
        if c.peakKW > 0 { d["peakKw"] = r1(c.peakKW) }
        if let m = c.knownDuration { d["minutes"] = Int((m / 60).rounded()) }
        if let a = c.avgKW { d["avgKw"] = r1(a) }
        if let s = c.socStart { d["socStart"] = r1(s) }
        if let s = c.socEnd { d["socEnd"] = r1(s) }
        if c.isEstimated { d["estimated"] = true; d["estimatedKWh"] = ((c.estKWh ?? 0) * 100).rounded() / 100 }
        if c.kindUncertain { d["kindUncertain"] = true }
        queueForHA(d)
    }
}

// MARK: - Selbsttest (nur Debug, Startargument -selftest)

#if DEBUG
extension OBDSession {
    static func selfTest() {
        var fails: [String] = []
        func check(_ ok: Bool, _ name: String) { if !ok { fails.append(name) } }
        func gap(_ a: Double, _ b: Double, _ eA: Double?, _ eB: Double?, _ m: Double, _ moved: Bool?, _ saw: Bool) -> Double? {
            gapEnergy(socA: a, socB: b, eA: eA, eB: eB, cap: 77, measuredSoc: m, measuredE: m, moved: moved, sawCharging: saw)
        }
        check(abs((gap(10, 81, 7.7, 62.4, 0, false, true) ?? 0) - 54.7) < 0.1, "lange Ladung")
        check(abs((gap(10, 81, 7.7, 62.4, 0.3, false, true) ?? 0) - 54.4) < 0.1, "bereits gemessen")
        check(gap(50, 52, nil, nil, 0, false, false) == nil, "+2 % im Stand")
        check(gap(50, 54, nil, nil, 0, true, false) == nil, "+4 % gefahren")
        check(gap(50, 55, 38.5, 38.6, 0, nil, false) == nil, "Energie unverändert")
        check(abs((gap(40, 70, nil, nil, 0, nil, false) ?? 0) - 23.1) < 0.1, "+30 % ohne Energiewerte")
        check(gap(60, 50, nil, nil, 0, false, false) == nil, "Ladestand fällt")
        let old = #"[{"id":"6A0E1C2B-0000-4000-8000-00000000B001","start":0,"end":600,"kWh":2,"peakKW":10}]"#
        check((try? JSONDecoder().decode([ChargeRecord].self, from: Data(old.utf8)))?.first?.isEstimated == false, "altes charges.json")
        check(abs(ChargeTable.kW(soc: 45, temp: 7) - 57) < 1 && abs(ChargeTable.kW(soc: 75, temp: 9) - 33.5) < 1, "Ladetabelle Eichpunkte")
        check(ChargeTable.kW(soc: 0, temp: -40) == 25 && ChargeTable.kW(soc: 100, temp: 60) == 60, "Ladetabelle Ränder")
        func est(_ l: ChargeLearner, _ s: Double, _ t: Double) -> Double { ChargeTable.kW(soc: s, temp: t) + l.correction(soc: s, temp: t, prior: { ChargeTable.kW(soc: $0, temp: $1) }) }
        var cl = ChargeLearner()
        check(abs(est(cl, 74.8, 9) - 33) < 2 && abs(est(cl, 73.9, 11) - 37) < 2, "bekannte Autowerte")
        check(est(cl, 10, 30) == ChargeTable.kW(soc: 10, temp: 30), "fern aller Werte = Tabelle")
        cl.addCarValue(soc: 40, temp: 20, kW: 80)
        check(abs(est(cl, 40, 20) - 80) < 0.5, "eigene Ablesung")
        var near = ChargeLearner(); near.addCarValue(soc: 74.8, temp: 9, kW: 50)
        check(abs(est(near, 74.8, 9) - 50) < 0.5, "eigene Ablesung neben eingebautem Wert")
        var dc = ChargeLearner()
        for _ in 0..<10 { dc.record(soc: 75, temp: 10, kW: 80) }
        check(est(dc, 75, 10) > 40, "gemessene Leistung hebt an")
        check((try? JSONDecoder().decode(ChargeLearner.self, from: Data(#"{"bins":{}}"#.utf8))) != nil, "alte Lerndaten")
        var a = TripRecord(); a.km = 10; a.kWh = 2; a.movingSec = 600; a.end = Date().addingTimeInterval(-600)
        var b = TripRecord(); b.km = 5; b.kWh = 1; b.movingSec = 300
        let t = mergeTrips(a, b)
        check(t.km == 15 && t.kWh == 3 && t.id == a.id && t.end == b.end, "Fahrt zusammenführen")
        var c1 = ChargeRecord(); c1.start = Date().addingTimeInterval(-7200); c1.end = c1.start.addingTimeInterval(1800); c1.socStart = 20; c1.socEnd = 30; c1.kWh = 8; c1.peakKW = 10
        var c2 = c1; c2.id = UUID(); c2.start = c1.end.addingTimeInterval(900); c2.end = c2.start.addingTimeInterval(600); c2.socStart = 30; c2.socEnd = 35; c2.kWh = 4
        check(ChargeRecord.merged(c1, c2, tripStarts: [])?.kWh == 12, "Teile zusammenführen")
        check(ChargeRecord.merged(c1, c2, tripStarts: [c1.end.addingTimeInterval(300)]) == nil, "Fahrt dazwischen")
        var y = TripRecord(); y.start = Date().addingTimeInterval(-30 * 3600); y.end = y.start.addingTimeInterval(3600); y.km = 400
        var z = TripRecord(); z.start = Date().addingTimeInterval(-3600); z.end = Date()
        check(JourneyStore.suggestion(trips: [z, y]).from <= y.start, "Reisevorschlag mit Übernachtung")
        print(fails.isEmpty ? "SELFTEST OK" : "SELFTEST FAILED: " + fails.joined(separator: ", "))
    }
}
#endif

// MARK: - Demo (nur Debug, Startargument -demo-charges)

#if DEBUG
extension ChargeStore {
    static func demoCharges() -> [ChargeRecord] {
        var seed: UInt64 = 0xC0FFEE
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
        let now = Date()
        var out: [ChargeRecord] = []
        for i in 0..<28 {
            let dc = rnd() < 0.3
            let day = Double(i) * 1.6 + rnd() * 0.8
            var c = ChargeRecord()
            let s0 = dc ? 8 + rnd() * 25 : 25 + rnd() * 35
            let s1 = dc ? min(95, s0 + 40 + rnd() * 30) : min(100, s0 + 20 + rnd() * 45)
            c.start = now.addingTimeInterval(-day * 86400 - (dc ? 3600 : 40000))
            c.socStart = s0; c.socEnd = s1; c.tempStart = dc ? 8 + rnd() * 10 : 12 + rnd() * 8
            let peak = dc ? 70 + rnd() * 110 : 10.2 + rnd() * 0.7
            var cv: [[Double]] = []
            var kwh = 0.0, t = 0.0, soc = s0, peakSeen = 0.0
            while soc < s1 {
                let kw: Double
                if dc { let f = soc < 55 ? 1.0 : max(0.18, 1 - (soc - 55) / 55); kw = max(14, peak * f * (0.95 + rnd() * 0.08)) }
                else { kw = soc > 97 ? 3 : peak * (0.97 + rnd() * 0.04) }
                cv.append([soc, kw]); peakSeen = max(peakSeen, kw)
                let dt = 60.0                      // pro Demo-Punkt eine Minute
                kwh += kw * dt / 3600; t += dt; soc += kw * dt / 3600 / 79 * 100
            }
            c.kWh = kwh; c.peakKW = peakSeen; c.end = c.start.addingTimeInterval(t); c.curve = cv
            c.tempMax = (c.tempStart ?? 10) + (dc ? 12 : 3)
            out.append(c)
        }
        out.removeAll { JourneyDemo.window.contains($0.start) }
        out += JourneyDemo.charges()
        return out.sorted { $0.start > $1.start }
    }
}
#endif

// MARK: - Ansicht

/// Tab „Fahrten“: oben Umschalter Fahrten | Laden
struct DriveLogView: View {
    let obd: OBDSession                  // ohne Beobachtung, siehe TripsView
    init(obd: OBDSession) { self.obd = obd }
    @AppStorage("id7logseg") private var seg = 0
    @ViewBuilder private var content: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-journey-detail") {
            JourneyDebugRoot(obd: obd)
        } else if seg >= 2 {
            let all = ChargeStore.demoCharges()
            NavigationStack { ChargeDetailView(c: (seg == 2 ? all.first(where: { $0.isDC }) : all.first(where: { !$0.isDC })) ?? all[0]) }
        } else if seg == 0 { TripsView(obd: obd, store: obd.trips) } else { ChargesView(obd: obd, store: obd.charges) }
        #else
        if seg == 0 { TripsView(obd: obd, store: obd.trips) } else { ChargesView(obd: obd, store: obd.charges) }
        #endif
    }
    var body: some View {
        VStack(spacing: 0) {
            Picker("Bereich", selection: $seg) { Text("Fahrten").tag(0); Text("Laden").tag(1) }
                .pickerStyle(.segmented).padding(.horizontal).padding(.top, 6).padding(.bottom, 2)
            content
        }
    }
}

struct ChargesView: View {
    let obd: OBDSession
    @ObservedObject var store: ChargeStore
    @State private var liveCharging = false
    @AppStorage("tripRange") private var range: TripRange = .d30
    @State private var kind = 0               // 0 alle, 1 AC, 2 DC
    @State private var selected: UUID?
    @State private var confirmClear = false

    private static let dayFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EE d. MMM, HH:mm"; return f }()
    private func dur(_ s: TimeInterval) -> String { let m = Int(s / 60); return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min" }
    private func kindColor(_ dc: Bool) -> Color { dc ? .chargeDC : .chargeAC }

    var body: some View {
        NavigationStack {
            let inRange = store.filtered(range)
            let st = ChargeStats(inRange)
            let shown = inRange.filter { kind == 0 || (kind == 1 && !$0.isDC) || (kind == 2 && $0.isDC) }
            List {
                Section {
                    Picker("Zeitraum", selection: $range) { ForEach(TripRange.allCases) { r in Text(r.rawValue).tag(r) } }.pickerStyle(.segmented)
                    Picker("Art", selection: $kind) { Text("Alle").tag(0); Text("AC").tag(1); Text("DC").tag(2) }.pickerStyle(.segmented)
                }
                if liveCharging { LiveChargeSection() }
                if inRange.isEmpty && !liveCharging {
                    Section { Text("Noch kein Ladevorgang aufgezeichnet. Die App misst das Laden, solange sie mit dem Adapter verbunden ist; ohne Verbindung geladene Energie wird beim nächsten Kontakt geschätzt (≈). AC oder DC wird aus der Spitzenleistung erkannt: bis 11 kW AC, darüber DC.").font(.footnote).foregroundStyle(.secondary) }
                } else if !inRange.isEmpty {
                    kpiSection(st)
                    if shown.count >= 2 { chartSection(shown) }
                    recordsSection(st)
                    listSection(shown)
                    Section {
                        ShareLink("Als CSV exportieren", item: CSVFile(name: "Ladevorgaenge", text: store.csv), preview: SharePreview("Ladevorgaenge.csv"))
                        Button("Alle Ladevorgänge löschen", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .navigationTitle("Laden")
            .navigationBarTitleDisplayMode(.inline)
            .onReceive(obd.$curCharge.map { $0 != nil }.removeDuplicates()) { liveCharging = $0 }
            .navigationDestination(for: UUID.self) { id in
                if let c = store.charges.first(where: { $0.id == id }) { ChargeDetailView(c: c) } else { Text("Ladevorgang nicht gefunden.") }
            }
            .confirmationDialog("Alle Ladevorgänge löschen?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { store.removeAll() }
            }
        }
    }

    private func part(_ title: String, _ p: ChargeStats.Part, _ col: Color) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.headline).foregroundStyle(col)
            Text(fmt(p.kWh, 0)).font(.title2.weight(.bold).monospacedDigit())
            Text("kWh").font(.caption).foregroundStyle(.secondary)
            Text("\(p.n) Ladungen").font(.caption).foregroundStyle(.secondary)
            Text(p.avgKW.map { "Ø \(fmt($0, 1)) kW" } ?? "Ø –").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(p.n > 0 ? "max \(fmt(p.peak, 0)) kW" : "max –").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }

    private func kpiSection(_ st: ChargeStats) -> some View {
        Section(range.rawValue) {
            HStack(alignment: .center) {
                part("AC", st.ac, .chargeAC)
                ZStack {
                    Circle().stroke(Color.chargeAC.opacity(0.9), lineWidth: 12)
                    Circle().trim(from: 0, to: CGFloat(st.dcShare ?? 0)).stroke(Color.chargeDC, style: StrokeStyle(lineWidth: 12, lineCap: .butt)).rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(st.dcShare.map { "\(Int(($0 * 100).rounded())) %" } ?? "–").font(.headline.monospacedDigit())
                        Text("DC").font(.caption2).foregroundStyle(.secondary)
                    }
                }.frame(width: 84, height: 84)
                part("DC", st.dc, .chargeDC)
            }.padding(.vertical, 4)
            Text("Anteil nach geladener Energie. Art (AC/DC) aus der Spitzenleistung erkannt – ab \(Int(ChargeRecord.dcThreshold)) kW gilt DC.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func chartSection(_ shown: [ChargeRecord]) -> some View {
        let items = Array(shown.prefix(30).reversed())
        return Section("Energie je Ladevorgang (kWh)") {
            ChargeBarChart(items: items, selected: $selected)
            if let id = selected, let c = items.first(where: { $0.id == id }) {
                NavigationLink(value: c.id) {
                    HStack {
                        Circle().fill(kindColor(c.isDC)).frame(width: 10, height: 10)
                        Text("\(Self.dayFmt.string(from: c.start)) · \(c.typeLabel)").font(.subheadline)
                        Spacer()
                        Text(c.kWhText).font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }
            } else {
                Text("Balken antippen für Details").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func recordsSection(_ st: ChargeStats) -> some View {
        Section("Rekorde") {
            if let c = st.biggest { rec("battery.100.bolt", "Größte Ladung", c, c.kWhText) }
            if let c = st.fastest { rec("bolt.fill", "Höchste Leistung", c, "\(fmt(c.peakKW, 0)) kW") }
            if let c = st.longest { rec("clock", "Längste Ladung", c, dur(c.duration)) }
        }
    }
    private func rec(_ icon: String, _ title: String, _ c: ChargeRecord, _ value: String) -> some View {
        NavigationLink(value: c.id) {
            HStack {
                Image(systemName: icon).foregroundStyle(kindColor(c.isDC)).frame(width: 28)
                VStack(alignment: .leading) { Text(title).font(.subheadline.weight(.semibold)); Text("\(Self.dayFmt.string(from: c.start)) · \(c.typeLabel)").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(value).font(.headline.monospacedDigit())
            }
        }
    }

    private func listSection(_ shown: [ChargeRecord]) -> some View {
        Section("Ladevorgänge") {
            ForEach(shown) { c in
                NavigationLink(value: c.id) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Circle().fill(kindColor(c.isDC)).frame(width: 10, height: 10)
                            Text(Self.dayFmt.string(from: c.start)).font(.subheadline.weight(.semibold))
                            Text(c.typeLabel).font(.caption.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 1)
                                .background(kindColor(c.isDC).opacity(0.25), in: Capsule()).foregroundStyle(kindColor(c.isDC))
                            Spacer()
                            Text(c.kWhText).font(.subheadline.monospacedDigit()).foregroundStyle(kindColor(c.isDC))
                        }
                        Text("\(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) % · \(c.durText) · \(c.peakText)\(c.avgKW.map { " · Ø \(fmt($0, 1)) kW" } ?? "")")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { idx in store.remove(Set(idx.map { shown[$0].id })) }
        }
    }
}

/// Laufender Ladevorgang: nur dieser Abschnitt folgt den Live-Werten
private struct LiveChargeSection: View {
    @EnvironmentObject var obd: OBDSession
    private func dur(_ s: TimeInterval) -> String { let m = Int(s / 60); return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min" }
    private static let timeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    var body: some View {
        if let c = obd.curCharge {
            Section("Ladevorgang") {
                VStack(alignment: .leading, spacing: 0) {          // eine Zeile: der Hinweis unten ist meist leer
                HStack {
                    Image(systemName: c.isDC ? "bolt.fill" : "powerplug.fill").foregroundStyle(c.isDC ? Color.chargeDC : Color.chargeAC).font(.title2)
                    VStack(alignment: .leading) {
                        Text("\(c.typeName) · \(c.kWhText)").font(.title3.weight(.semibold).monospacedDigit())
                        Text("\(dur(c.duration)) · Spitze \(fmt(c.peakKW, 1)) kW\(c.peakKW < ChargeRecord.dcThreshold ? " (Art vorläufig)" : "")").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) %").font(.headline.monospacedDigit())
                }
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    if ctx.date.timeIntervalSince(c.end) > 90 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Laden zuletzt gesehen \(Self.timeFmt.string(from: c.end)) – wird ergänzt, sobald das Auto wieder erreichbar ist.").font(.footnote).foregroundStyle(.secondary)
                            Button("Jetzt abschließen") { obd.finishCharge() }.buttonStyle(.bordered)
                        }.padding(.top, 8)
                    }
                }
                }
            }
        }
    }
}

struct ChargeBarChart: View {
    let items: [ChargeRecord]          // alt → neu
    @Binding var selected: UUID?
    private static let f: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d.M."; return f }()
    var body: some View {
        let top = max(10.0, (items.map { $0.kWh }.max() ?? 0) * 1.15)
        let step = top > 60 ? 20.0 : 10.0
        let ticks = Array(stride(from: 0.0, through: top, by: step))
        VStack(spacing: 2) {
            GeometryReader { g in
                let w = max(10, g.size.width - 34), h = max(10, g.size.height)
                ZStack(alignment: .topLeading) {
                    ForEach(ticks, id: \.self) { v in
                        let y = h * CGFloat(1 - v / top)
                        Rectangle().fill(Color.white.opacity(v == 0 ? 0.35 : 0.12)).frame(width: w, height: 1).offset(y: y)
                        Text("\(Int(v))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 30, alignment: .leading).offset(x: w + 4, y: y - 7)
                    }
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(items) { c in
                            RoundedRectangle(cornerRadius: 3).fill(c.isDC ? Color.chargeDC : Color.chargeAC)
                                .opacity(selected == nil || selected == c.id ? 1 : 0.35)
                                .frame(maxWidth: 30, minHeight: 2, maxHeight: max(2, h * CGFloat(max(0, c.kWh) / top)))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onTapGesture { selected = selected == c.id ? nil : c.id }
                        }
                    }.frame(width: w, height: h)
                }
            }.frame(height: 140)
            GeometryReader { g in
                let w = max(10, g.size.width - 34)
                let n = max(1, items.count)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                        if i % 5 == 0 {
                            Text(Self.f.string(from: c.start)).font(.caption2).foregroundStyle(.secondary).fixedSize()
                                .position(x: w * (CGFloat(i) + 0.5) / CGFloat(n), y: 8)
                        }
                    }
                }
            }.frame(height: 16)
        }
    }
}

struct ChargeDetailView: View {
    let c: ChargeRecord
    private static let f: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"; return f }()
    private var col: Color { c.isDC ? .chargeDC : .chargeAC }
    private func tile(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) { Text(v).font(.title3.weight(.semibold).monospacedDigit()); Text(l).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity)
    }
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.f.string(from: c.start)).font(.subheadline).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline) {
                        Text(c.kWhText).font(.system(size: 40, weight: .bold, design: .rounded)).foregroundStyle(col)
                        Text(c.typeLabel).font(.headline).padding(.horizontal, 8).padding(.vertical, 2).background(col.opacity(0.25), in: Capsule()).foregroundStyle(col)
                    }
                }
                HStack {
                    tile("\(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) %", "Ladestand")
                    tile(c.knownDuration.map { "\(Int($0 / 60)) min" } ?? "–", c.knownDuration == nil ? "Zeit unbekannt" : "Dauer")
                }
                HStack {
                    tile(c.peakKW > 0 ? "\(c.isEstimated ? "≥ " : "")\(fmt(c.peakKW, 1)) kW" : "–", "Spitze")
                    tile(c.avgKW.map { "\(fmt($0, 1)) kW" } ?? "–", "Ø Leistung")
                }
                if c.tempStart != nil || c.tempMax != nil {
                    HStack {
                        tile(c.tempStart.map { "\(fmt($0, 0)) °C" } ?? "–", "Akku Start")
                        tile(c.tempMax.map { "\(fmt($0, 0)) °C" } ?? "–", "Akku max.")
                    }
                }
            }
            if c.isEstimated {
                Section {
                    Text("Teilweise geschätzt: Das iPhone war beim Laden nicht verbunden. Energie aus Energieinhalt bzw. Ladestand berechnet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let cv = c.curve, cv.count >= 2 {
                Section("Ladekurve (kW über Ladestand)") {
                    ChargeCurveView(points: cv, color: col).frame(height: 190).padding(.vertical, 4)
                    Text("Gemessen etwa alle 10 Sekunden, bei sehr langen Ladungen seltener.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Ladevorgang")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ChargeCurveView: View {
    let points: [[Double]]
    let color: Color
    var body: some View {
        let socs = points.map { $0[0] }, kws = points.map { $0[1] }
        let x0 = max(0, (socs.min() ?? 0).rounded(.down) - 2), x1 = min(100, (socs.max() ?? 100).rounded(.up) + 2)
        let top = max(12.0, (kws.max() ?? 10) * 1.15)
        let step = top > 100 ? 50.0 : (top > 40 ? 20.0 : 5.0)
        let ticks = Array(stride(from: 0.0, through: top, by: step))
        GeometryReader { g in
            let w = max(10, g.size.width - 34), h = max(10, g.size.height - 18)
            let span = max(1, x1 - x0)
            let pts = points.map { CGPoint(x: w * CGFloat(($0[0] - x0) / span), y: h * CGFloat(1 - min($0[1], top) / top)) }
            ZStack(alignment: .topLeading) {
                ForEach(ticks, id: \.self) { v in
                    let y = h * CGFloat(1 - v / top)
                    Rectangle().fill(Color.white.opacity(v == 0 ? 0.35 : 0.12)).frame(width: w, height: 1).offset(y: y)
                    Text("\(Int(v))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 30, alignment: .leading).offset(x: w + 4, y: y - 7)
                }
                Path { p in
                    guard let f = pts.first, let l = pts.last else { return }
                    p.move(to: CGPoint(x: f.x, y: h)); p.addLine(to: f)
                    for q in pts.dropFirst() { p.addLine(to: q) }
                    p.addLine(to: CGPoint(x: l.x, y: h)); p.closeSubpath()
                }.fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: f); for q in pts.dropFirst() { p.addLine(to: q) }
                }.stroke(color, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                HStack {
                    Text("\(Int(x0)) %"); Spacer(); Text("\(Int(x1)) %")
                }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: w).offset(y: h + 3)
            }
        }
    }
}
