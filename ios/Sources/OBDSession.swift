import Foundation
import Combine
import UIKit
import UserNotifications

/// ELM327-Protokoll und Abfrageschleife für den VW ID.7 (MEB). Nur lesend:
/// gesendet werden ausschließlich AT-Einstellbefehle und UDS-Dienst 22 (ReadDataByIdentifier).
@MainActor
final class OBDSession: ObservableObject {
    enum OBDError: Error { case timeout(String), disconnected }

    // Abfragegruppen (Steuergerät-Adressen, wie in der Web-App)
    static let groups: [String: [String]] = [
        "bms":  ["ATSP7", "ATCP17", "ATSHFC007B", "ATFCSH17FC007B", "ATCRA17FE007B", "ATFCSD300000", "ATFCSM1", "ATST96"],
        "e710": ["ATSP6", "ATSH710", "ATFCSH710", "ATCRA77A", "ATFCSD300000", "ATFCSM1"],
        "drive": ["ATSP7", "ATCP17", "ATSHFC007C", "ATFCSH17FC007C", "ATCRA17FE007C", "ATFCSD300000", "ATFCSM1"],
        "motor": ["ATSP7", "ATCP17", "ATSHFC0076", "ATFCSH17FC0076", "ATCRA17FE0076", "ATFCSD300000", "ATFCSM1"],
        "hvac": ["ATSP6", "ATSH746", "ATFCSH746", "ATCRA7B0", "ATFCSD300000", "ATFCSM1"]
    ]

    struct PID {
        let key: String, group: String, cmd: String, every: Int, optional: Bool
        var page: String? = nil                                   // nur abfragen, solange diese Seite offen ist
        var also: [(key: String, decode: ([UInt8]) -> Double?)] = []   // weitere Werte aus derselben Antwort
        let decode: ([UInt8]) -> Double?
    }

    // Bestätigte PIDs am ID.7 (siehe Web-App)
    static let pids: [PID] = [
        PID(key: "speed", group: "bms", cmd: "22F40D", every: 1, optional: false) { b in b.count >= 1 ? Double(b[0]) : nil },
        PID(key: "current", group: "bms", cmd: "221E3E", every: 1, optional: false) { b in
            b.count >= 4 ? 1500 - Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])) / 100 : nil },
        // Motordrehzahl (OBDb ID.4, 22 F40C: 16 Bit vorzeichenbehaftet / 4)
        PID(key: "rpm", group: "bms", cmd: "22F40C", every: 2, optional: true) { b in b.count >= 2 ? OBDSession.i16(b[0], b[1]) / 4 : nil },
        // Motordrehmoment (OBDb ID.4, Steuergerät 0x76, 22 033B: 16 Bit vorzeichenbehaftet in Nm; am ID.7 unbestätigt)
        PID(key: "torque", group: "motor", cmd: "22033B", every: 3, optional: true) { b in b.count >= 2 ? OBDSession.i16(b[0], b[1]) : nil },
        // Kilometerstand (OBDb ID.4, Steuergerät 0x76, 22 295A: 24 Bit, km; am ID.7 unbestätigt) – nur im Stand, nur bei Bedarf
        PID(key: "odo", group: "motor", cmd: "22295A", every: 30, optional: true) { b in
            guard b.count >= 3 else { return nil }
            let v = Double(Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2]))
            return v >= 1 && v < 1_500_000 ? v : nil },
        PID(key: "voltage", group: "bms", cmd: "221E3B", every: 2, optional: false) { b in b.count >= 2 ? Double(Int(b[0]) * 256 + Int(b[1])) / 4 : nil },
        PID(key: "soc", group: "bms", cmd: "22028C", every: 8, optional: false) { b in
            b.count >= 1 ? max(0, min(100, Double(b[0]) * 20.4 / 46 - 6.4)) : nil },
        PID(key: "batTemp", group: "bms", cmd: "222A0B", every: 8, optional: false) { b in b.count >= 1 ? Double(b[0]) / 2 - 40 : nil },
        PID(key: "range", group: "e710", cmd: "222AB6", every: 60, optional: true) { b in b.count >= 2 ? Double(Int(b[0]) * 256 + Int(b[1])) : nil },
        PID(key: "range2", group: "e710", cmd: "222AB5", every: 60, optional: true) { b in b.count >= 2 ? Double(Int(b[0]) * 256 + Int(b[1])) : nil },
        PID(key: "energy", group: "e710", cmd: "222AB8", every: 60, optional: true) { b in b.count >= 4 ? Double(Int(b[2]) * 256 + Int(b[3])) * 0.025 : nil },
        // ---- Seite „Temperaturen“ (OBDb ID.4, am ID.7 teils unbestätigt) ----
        // Akku-Kühlmittel: Austritt = Bytes A,B; Eintritt = Bytes C,D (vorzeichenbehaftet, ÷64 °C)
        PID(key: "bOut", group: "bms", cmd: "22189D", every: 6, optional: true, page: "temp",
            also: [(key: "bIn", decode: { b in b.count >= 4 ? OBDSession.i16(b[2], b[3]) / 64 : nil })]) { b in b.count >= 2 ? OBDSession.i16(b[0], b[1]) / 64 : nil },
        // Antriebssteuergerät: 32-Bit-Gleitkommazahl (°C)
        PID(key: "mot", group: "drive", cmd: "224672", every: 8, optional: true, page: "temp") { b in
            b.count >= 4 ? Double(Float(bitPattern: UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))) : nil },
        // Klimasteuergerät: Kompressorleistung = Bytes F,G in Watt (65535 = ungültig)
        PID(key: "acPow", group: "hvac", cmd: "220800", every: 6, optional: true) { b in
            b.count >= 7 && !(b[5] == 255 && b[6] == 255) ? Double(Int(b[5]) * 256 + Int(b[6])) / 1000 : nil },
        PID(key: "acRpm", group: "hvac", cmd: "222603", every: 6, optional: true, page: "temp") { b in b.count >= 1 ? Double(b[0]) * 100 : nil },
        PID(key: "evap", group: "hvac", cmd: "222612", every: 8, optional: true, page: "temp") { b in b.count >= 2 ? OBDSession.i16(b[0], b[1]) / 10 : nil },
        PID(key: "cabin", group: "hvac", cmd: "222613", every: 8, optional: true, page: "temp") { b in b.count >= 2 ? OBDSession.i16(b[0], b[1]) / 10 : nil },
        PID(key: "outT", group: "hvac", cmd: "22260A", every: 8, optional: true) { b in b.count >= 1 ? Double(b[0]) * 0.5 - 50 : nil }
    ]

    nonisolated static func i16(_ a: UInt8, _ b: UInt8) -> Double { Double(Int16(bitPattern: UInt16(a) << 8 | UInt16(b))) }

    let link = BLELink()
    let locator = RoadLocator()

    // Messwerte, Zellen und Protokoll ändern sich sehr oft: die Ansichten werden dafür gebündelt aktualisiert (publishSoon)
    private(set) var values: [String: (v: Double, t: Date)] = [:] { didSet { publishSoon() } }
    private(set) var cells: [Double?] = Array(repeating: nil, count: 96) { didSet { publishSoon() } }
    var logLines: [String] = [] { didSet { publishSoon() } }
    private var publishPending = false
    private func publishSoon() {
        guard !publishPending else { return }
        publishPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self else { return }
            self.publishPending = false
            self.objectWillChange.send()
        }
    }
    @Published var status = "Starte …"
    private func setStatus(_ s: String) { if status != s { status = s } }
    @Published var cellsVisible = false
    @Published var haStatus = "–"
    private var haInFlight: Set<Data> = []
    @Published var tempVisible = false

    // Eco-Tempo + Straßentyp
    @Published private(set) var eco: EcoModel = {
        if let d = UserDefaults.standard.data(forKey: "id7eco"), let m = try? JSONDecoder().decode(EcoModel.self, from: d), m.S.allSatisfy({ $0.isFinite }) { return m }
        return EcoModel()
    }()
    @Published private(set) var road = RoadDetector()
    @Published private(set) var consNow: Double?     // Verbrauch aktuell in kWh/100 km (geglättet)
    private var recentSpeeds: [Double] = []
    private var tickTask: Task<Void, Never>?
    private var saveCount = 0
    var tickCount = 0

    // Laufende Fahrt (Summen aus Leistung × Zeit und Tempo × Zeit, netto inkl. Rekuperation)
    let trips = TripStore()
    @Published private(set) var cur: TripRecord = {
        if let d = UserDefaults.standard.data(forKey: "id7curTrip"), let t = try? JSONDecoder().decode(TripRecord.self, from: d) { return t }
        return TripRecord()
    }()
    var tripKm: Double { cur.km }
    var tripKWh: Double { cur.kWh }
    private var lastTripTick = Date()
    /// Schlafmodus: Antwortet das Auto längere Zeit nicht (abgestellt), ruht die Abfrage – ständiges Anfragen hält die Steuergeräte wach
    /// und kann die Alarmanlage auslösen. 0 = nur beim Öffnen der App prüfen, 1 = alle 10 Min. eine Anfrage, 2 = immer weiter abfragen.
    @Published private(set) var sleeping = false {
        didSet { UIApplication.shared.isIdleTimerDisabled = !sleeping }     // Display bleibt an, außer das Auto schläft
    }
    private var wakeRequest = false
    func wake() { wakeRequest = true }
    private var sleepMode: Int { UserDefaults.standard.object(forKey: "id7sleep") == nil ? 1 : UserDefaults.standard.integer(forKey: "id7sleep") }
    private var lastTripSample: (sp: Double, p: Double, t: Date)?
    // Ladevorgänge (Auswertung in Charges.swift)
    let charges = ChargeStore()
    let journeys = JourneyStore()
    @Published var curCharge: ChargeRecord? = OBDSession.loadCurCharge()
    var lastChargeTick = Date()
    var lastChargeSample = Date.distantPast
    var chargeSampleInterval: TimeInterval = 10     // verdoppelt sich, wenn die Ladekurve voll ist
    var chargeOfflineSince: Date?
    private var chargingSince: Date?
    private var offlineSince: Date?
    private var lastEff: Int?
    /// Ø-Verbrauch in kWh/100 km, erst ab 0,5 km Strecke
    var tripAvg: Double? { cur.avgCons }
    func resetTrip() { finishTrip() }
    /// Beendet die laufende Fahrt; ab 0,5 km wird sie im Fahrtenprotokoll gespeichert.
    func finishTrip() {
        if !odoDirty, let o = odoStanding, cur.odoStart != nil { cur.odoEnd = o }
        cur.reconcileWithOdometer()
        cur.repairStart()
        if cur.km >= 0.5, cur.movingSec >= 60 { trips.add(cur); sendTripToHA(cur) }
        cur = TripRecord(); saveTrip()
    }
    private var savedTrip: TripRecord?
    private func saveTrip() {
        guard cur != savedTrip, let d = try? JSONEncoder().encode(cur) else { return }
        UserDefaults.standard.set(d, forKey: "id7curTrip"); savedTrip = cur
    }
    private func tripTick() {
        let now = Date(); let dt = max(0, min(8, now.timeIntervalSince(lastTripTick))); lastTripTick = now
        if cur.km > 0, now.timeIntervalSince(cur.end) > 1800 { finishTrip() }                    // liegen gebliebene Fahrt (z. B. App war beendet)
        if link.state != .ready {
            if offlineSince == nil { offlineSince = now }
            if cur.km > 0, now.timeIntervalSince(offlineSince!) > 600 { finishTrip() }       // Auto aus / Adapter weg
            return
        }
        offlineSince = nil
        if charging { if chargingSince == nil { chargingSince = now }; if now.timeIntervalSince(chargingSince!) > 60, cur.km > 0 { finishTrip() }; return }   // neue Fahrt nach dem Laden
        chargingSince = nil
        // Fehlt ein Messwert kurz (langsame Abfrage), gilt der letzte Wert bis zu 6 s weiter – sonst gehen Strecke und Energie verloren
        if let s0 = speed, let p0 = power { lastTripSample = (s0, p0, now) }
        guard let ls = lastTripSample, now.timeIntervalSince(ls.t) <= 6 else { return }
        let sp = ls.sp, p = ls.p
        // Start der Fahrt = erstes echtes Fahren (> 1 km/h); Rauschen im Stand davor zählt nicht
        if cur.movingSec == 0 && sp > 1 { cur.km = 0; cur.kWh = 0; cur.regenKWh = 0; cur.maxSpeed = 0; cur.effSum = 0; cur.effN = 0; cur.start = now; cur.socStart = soc; cur.odoStart = odoDirty ? nil : odoStanding; cur.odoEnd = nil; cur.kmIntegrated = nil; cur.kmCorrected = nil }
        if sp > 1 { odoDirty = true }
        cur.km += sp * dt / 3600
        cur.kWh += p * dt / 3600
        if p < 0 { cur.regenKWh += -p * dt / 3600 }
        if sp > 1 {
            cur.movingSec += dt
            if let ot = outsideTemp { cur.tempSum = (cur.tempSum ?? 0) + ot * dt; cur.tempSec = (cur.tempSec ?? 0) + dt }
            var rs = cur.roadSec ?? [:]
            rs[road.current.tripKey, default: 0] += dt       // Straßentyp live bekannt (manuell, GPS oder Tempoverlauf)
            cur.roadSec = rs
        }
        cur.maxSpeed = max(cur.maxSpeed, sp)
        if sp >= 20, let e = lastEff { cur.effSum += Double(e); cur.effN += 1 }
        if let sc = soc { cur.socEnd = sc; if cur.socStart == nil { cur.socStart = sc } }
        cur.end = now
    }

    // Fehlerspeicher
    @Published private(set) var dtcResults: [DTCEcuResult] = []
    @Published private(set) var dtcBusy = false
    @Published private(set) var dtcMsg = ""
    @Published private(set) var dtcTime: Date?
    private var dtcJob = false
    private var group = "" { didSet { if group.isEmpty { atState = [:] } } }
    private var atState: [String: String] = [:]          // zuletzt gesetzte AT-Befehle (nur Änderungen senden)
    // Kilometerstand für die Fahrten (nur Messung im Stand zählt)
    var odoStanding: Double?
    var odoDirty = false
    var odoRetryAt = Date.distantPast
    private var odoFails = 0
    private var timeoutStreak = 0
    private var qCount = 0, qTimeouts = 0, qSince = Date()
    @Published var linkStats = "–"

    private var buf = ""
    private var waiter: CheckedContinuation<String, Error>?
    private var token = 0
    private var loop: Task<Void, Never>?

    init() {
        // letzte Außentemperatur behalten: das Klimasteuergerät antwortet nur bei laufender Klimaanlage
        if let a = UserDefaults.standard.array(forKey: "id7outT") as? [Double], a.count == 2, Date().timeIntervalSince1970 - a[1] < 6 * 3600 {
            values["outT"] = (a[0], Date(timeIntervalSince1970: a[1]))
        }
        // fortgesetzte Ladung: bereits ausgedünnte Ladekurve nicht wieder im 10-s-Takt füllen
        if let c = curCharge, let n = c.curve?.count, n >= 360 { chargeSampleInterval = max(10, c.duration / Double(n)) }
        link.onLog = { [weak self] s in MainActor.assumeIsolated { self?.log(s) } }
        link.onData = { [weak self] s in MainActor.assumeIsolated { self?.feed(s) } }
        link.onReady = { [weak self] in MainActor.assumeIsolated { self?.startLoop() } }
        link.onLost = { [weak self] in MainActor.assumeIsolated { self?.stopLoop(); self?.cancelPendingDtc(); self?.setStatus("Adapter getrennt – verbinde neu …") } }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { startDemo() }
        if ProcessInfo.processInfo.arguments.contains("-demo-trips") { seedDemoCharge() }
        #endif
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    private static let logFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    func log(_ s: String) {
        logLines.append("\(Self.logFmt.string(from: Date())) \(s)")
        if logLines.count > 400 { logLines.removeFirst(100) }
    }

    // MARK: Messwerte (nur frische Werte zählen)

    func val(_ k: String, maxAge: TimeInterval = 5) -> Double? {
        guard let e = values[k], Date().timeIntervalSince(e.t) <= maxAge else { return nil }
        return e.v
    }
    var speed: Double? { val("speed", maxAge: 3).flatMap { $0 <= 250 ? $0 : nil } }      // 255 = ungültig
    var current: Double? { val("current", maxAge: 5) }
    /// Motordrehzahl in U/min
    var motorRpm: Double? { val("rpm", maxAge: 4).flatMap { abs($0) < 20000 ? $0 : nil } }
    /// Drehmoment in Nm (positiv = Antrieb, negativ = Rekuperation). Direkt vom Steuergerät, sonst aus Leistung und Drehzahl berechnet (estimated = true).
    var torque: (nm: Double, estimated: Bool)? {
        if let t = val("torque", maxAge: 3), abs(t) < 1500 { return (t, false) }
        guard let n = motorRpm, abs(n) >= 300, let p = power else { return nil }
        let eta = 0.92
        let t = (p >= 0 ? p * eta : p / eta) * 9549 / abs(n)
        return (max(-800, min(800, t)), true)
    }
    var voltage: Double? { val("voltage", maxAge: 40) }
    var soc: Double? { val("soc", maxAge: 120) }
    var outsideTemp: Double? { val("outT", maxAge: 6 * 3600).flatMap { (-50...60).contains($0) ? $0 : nil } }
    var batTemp: Double? { val("batTemp", maxAge: 400).flatMap { (-40...80).contains($0) ? $0 : nil } }
    /// Geschätzte Schnellladefähigkeit in kW (≈): aus Akku-Temperatur und Ladestand, nur an wenigen Punkten (ca. 5–9 °C, 42–48 %) kalibriert.
    /// Der echte Wert der Infotainment-Anzeige ist per OBD nicht lesbar. Nur wenn die Temperatur frisch ist und nicht gerade geladen wird.
    var fastChargeEstimate: Int? {
        guard let t = batTemp, !charging else { return nil }
        let s = soc ?? 44
        let k = Self.chargePrior(soc: s, temp: t) + chargeLearner.correction(soc: s, temp: t, prior: { Self.chargePrior(soc: $0, temp: $1) })
        return Int(max(15, min(200, k)).rounded())
    }
    /// Grundformel (nur bei ca. 5–9 °C und 42–48 % kalibriert); wird durch gelernte Ladepunkte korrigiert
    nonisolated static func chargePrior(soc: Double, temp: Double) -> Double { max(15, min(130, 57 + 2.8 * (temp - 5) - 1.6 * (soc - 44))) }
    @Published private(set) var chargeLearner: ChargeLearner = {
        if let d = UserDefaults.standard.data(forKey: "id7chg"), let l = try? JSONDecoder().decode(ChargeLearner.self, from: d) { return l }
        return ChargeLearner()
    }()
    func resetChargeLearning() { chargeLearner = ChargeLearner(); UserDefaults.standard.removeObject(forKey: "id7chg") }
    private var chargeSamples = 0

    // MARK: Warnung bei niedrigem Ladestand
    /// Stufe, ab der gewarnt wird (aktive Warnung), nil = keine
    @Published var askChargeApp = false
    static let defaultChargeLink = "shortcuts://run-shortcut?name=Spitzenlader"
    /// Öffnet die Lade-App (frei einstellbarer Link); schlägt das fehl, Apple Karten mit Ladestationen in der Nähe
    func openChargeApp() {
        let link = UserDefaults.standard.string(forKey: "id7chargeLink") ?? Self.defaultChargeLink
        let fallback = URL(string: "maps://?q=Ladestation")!
        guard let u = URL(string: link.trimmingCharacters(in: .whitespaces)), u.scheme != nil else { UIApplication.shared.open(fallback); return }
        UIApplication.shared.open(u) { ok in if !ok { UIApplication.shared.open(fallback) } }
    }
    static var chargeAppEnabled: Bool { UserDefaults.standard.object(forKey: "id7chargeAsk") as? Bool ?? true }
    @Published private(set) var lowSocLevel: Int?
    private var warned: Set<Int> = []
    static func warnLevels() -> [Int] {
        let d = UserDefaults.standard
        guard d.object(forKey: "id7warn") == nil || d.bool(forKey: "id7warn") else { return [] }
        let a = d.object(forKey: "id7warn1") as? Int ?? 20, b = d.object(forKey: "id7warn2") as? Int ?? 10
        return Array(Set([a, b])).filter { $0 > 0 }.sorted(by: >)
    }
    static func requestNotificationPermission() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    private func checkLowSoc() {
        let levels = Self.warnLevels()
        guard let s = soc, !levels.isEmpty else { if lowSocLevel != nil { lowSocLevel = nil }; return }
        if charging { warned = []; if lowSocLevel != nil { lowSocLevel = nil }; return }
        let crossed = levels.filter { s <= Double($0) }
        if lowSocLevel != crossed.min() { lowSocLevel = crossed.min() }
        for l in levels where s >= Double(l) + 3 { warned.remove(l) }
        guard let l = crossed.min(), !warned.contains(l) else { return }
        warned.formUnion(crossed)
        let body = "\(fmt(s, 0)) %" + (rangeKm.map { " · Reichweite ca. \(fmt($0, 0)) km" } ?? "")
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            if Self.chargeAppEnabled { askChargeApp = true }
        } else {
            let c = UNMutableNotificationContent(); c.title = "Ladestand niedrig"; c.body = body + (Self.chargeAppEnabled ? " – tippen, um Ladestationen zu suchen" : ""); c.sound = .default
            c.interruptionLevel = .timeSensitive
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "lowsoc\(l)", content: c, trigger: nil))
        }
    }
    private func learnCharge() {
        guard charging, let p = power, let s = soc, let t = batTemp, -p >= 25 else { return }
        chargeLearner.record(soc: s, temp: t, kW: -p)
        chargeSamples += 1
        if chargeSamples % 30 == 0, let d = try? JSONEncoder().encode(chargeLearner) { UserDefaults.standard.set(d, forKey: "id7chg") }
    }
    /// Aktueller Energieinhalt des Akkus in kWh (vom Auto gemeldet)
    var energyKWh: Double? { val("energy", maxAge: 600).flatMap { (0...130).contains($0) ? $0 : nil } }
    /// Leistung in kW (positiv = Entladen/Fahren, negativ = Rekuperation/Laden)
    var power: Double? { if let v = voltage, let i = current { return v * i / 1000 } else { return nil } }
    var charging: Bool { if let s = speed, let p = power { return s < 1 && p <= -1.5 } else { return false } }
    var rangeKm: Double? {
        let r = val("range", maxAge: 600) ?? val("range2", maxAge: 600)
        return r.flatMap { (0...1000).contains($0) ? $0 : nil }
    }

    #if DEBUG
    /// Nur Debug-Build mit „-demo-trips“: einige gelernte Ladepunkte für die Anzeige (wird nicht gespeichert)
    private func seedDemoCharge() {
        var l = ChargeLearner()
        for si in 1..<19 {
            for tc in [2.5, 12.5, 22.5, 32.5] {
                let soc = Double(si) * 5 + 2.5
                let peak = 60 + 3 * tc
                let fall = soc < 60 ? 1.0 : max(0.3, 1 - (soc - 60) / 50)
                let kW = max(25, min(190, peak * fall))
                let key = "\(si)_\(Int((tc / 5).rounded(.down)))"
                l.bins[key] = ChargeLearner.Bin(soc: soc, temp: tc, kW: kW, n: 12)
            }
        }
        chargeLearner = l
    }
    #endif

    #if DEBUG
    /// Nur Debug-Build mit Startparameter „-demo“: Beispielwerte für Bildschirmtests, keine Verbindung nötig
    private func startDemo() {
        Task { [weak self] in
            var t = 0.0
            while !Task.isCancelled {
                guard let self else { return }
                let v = 92 + 18 * sin(t / 6)
                let now = Date()
                self.values["speed"] = (v, now); self.values["voltage"] = (352, now); self.values["current"] = (80 + 40 * sin(t / 6), now)
                self.values["torque"] = (210 * sin(t / 6) + 40, now); self.values["rpm"] = (3200 + 900 * sin(t / 6), now); self.values["soc"] = (ProcessInfo.processInfo.arguments.contains("-demo-low") ? 18 : 62, now); self.values["batTemp"] = (14.5, now); self.values["outT"] = (6.5, now); self.values["range"] = (310, now); self.values["energy"] = (52.3, now)
                self.setStatus("Verbunden: Demo ✓")
                t += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
    #endif

    // MARK: Eco-Tempo (jede Sekunde)

    private let live = LiveActivityManager()
    private func pushLive() {
        let st = ecoState
        var hint = 0, delta = 0
        switch st.hint { case .idle: hint = 0; case .ok: hint = 1; case .slower(let n): hint = 2; delta = -n }
        let cs = TachoAttributes.ContentState(
            speed: speed.map { Int($0.rounded()) }, power: power.map { ($0 * 10).rounded() / 10 },
            soc: soc.map { Int($0.rounded()) }, rangeKm: rangeKm.map { Int($0.rounded()) },
            hint: hint, delta: delta, eff: st.eff, ecoSpeed: st.vopt, connected: link.state == .ready && !sleeping)
        lastEff = st.eff
        live.update(cs, appActive: UIApplication.shared.applicationState == .active)
    }

    private func tick() {
        tickCount += 1
        pushLive()
        tripTick()
        learnCharge()
        checkLowSoc()
        chargeTick()
        updateLinkStats()
        if tickCount % 10 == 0 { saveTrip() }
        if tickCount % 300 == 0 { retryPendingHA() }     // z. B. erst nach dem Einbuchen ins Heim-WLAN erreichbar
        locator.setActive(locator.enabled && link.state == .ready && !sleeping && UIApplication.shared.applicationState == .active)
        locator.housekeeping()
        if road.gps != locator.stableRoad { road.gps = locator.stableRoad }
        if road.gpsLimit != locator.stableLimit { road.gpsLimit = locator.stableLimit }
        if let s = speed, s >= 15, let p = power { let i = p * 100 / s; consNow = consNow.map { $0 + (i - $0) * 0.2 } ?? i } else if consNow != nil { consNow = nil }
        guard let v = speed ?? locator.gpsSpeedKmh else { return }
        road.tick(v, dt: 1)
        if let s = speed, let p = power { eco.learn(v: s, pw: p, ac: compressorKW, recent: &recentSpeeds) }   // Lernen nur mit OBD-Tempo
        saveCount += 1
        if saveCount % 10 == 0, let d = try? JSONEncoder().encode(eco) { UserDefaults.standard.set(d, forKey: "id7eco") }
    }

    private func updateLinkStats() {
        let dt = Date().timeIntervalSince(qSince)
        guard dt >= 10 else { return }
        linkStats = link.state == .ready ? String(format: "%.1f Abfragen/s · %d Zeitüberschreitungen", Double(qCount) / dt, qTimeouts) + " (letzte \(Int(dt)) s)" : "–"
        qCount = 0; qTimeouts = 0; qSince = Date()
    }
    /// Kilometerstand laut Auto (nur wenn per OBD lesbar)
    var odometer: Double? { odoStanding ?? val("odo", maxAge: 86400) }

    func cycleRoad() { road.cycle() }
    /// Leistung des Klimakompressors in kW (nur bei laufender Klimaanlage lesbar)
    var compressorKW: Double? { val("acPow", maxAge: 300).flatMap { (0...12).contains($0) ? $0 : nil } }
    var ecoState: EcoState { eco.state(road: road.current, limit: road.limit, ac: compressorKW, speed: speed) }
    /// Reichweitengewinn in km, wenn man ab jetzt mit Eco-Tempo statt mit dem aktuellen Tempo führe
    func ecoExtraKm(_ s: EcoState) -> Int? {
        guard case .slower = s.hint, let e = energyKWh, let cn = s.costNow, cn > s.costOpt, s.costOpt > 0 else { return nil }
        let d = e * 100 / s.costOpt - e * 100 / cn
        return d >= 3 ? Int(d.rounded()) : nil
    }

    // MARK: Fehlerspeicher

    /// Nur im Stand und nur lesend (19 02 FF je Steuergerät)
    func startDtcScan() {
        guard link.state == .ready else { dtcMsg = "Erst mit dem Adapter verbinden."; return }
        if let s = speed, s > 5 { dtcMsg = "Nur im Stand möglich."; return }
        guard !dtcBusy else { return }
        dtcJob = true; dtcBusy = true; dtcMsg = "Starte …"
        if sleeping { dtcMsg = "Auto schläft – wird geweckt …"; wake() }
    }

    /// Verbindung weg, bevor die Schleife den Auftrag begonnen hat: Knopf wieder freigeben
    private func cancelPendingDtc() {
        guard dtcJob else { return }
        dtcJob = false; dtcBusy = false; dtcMsg = "Abgebrochen – Verbindung verloren."
    }

    private func dtcScan() async throws {
        var list: [DTCEcuResult] = []
        defer { dtcBusy = false }
        for e in dtcEcus {
            if Task.isCancelled { dtcMsg = "Abgebrochen – Verbindung verloren."; return }
            dtcMsg = "Frage \(e.name) …"
            do {
                for c in e.init_ { _ = try await send(c, timeout: 3) }
                let raw = try await send("1902FF", timeout: 5)
                list.append(DTCDecode.parse(raw, ecu: e))
            } catch OBDError.disconnected { dtcMsg = "Abgebrochen – Verbindung verloren."; throw OBDError.disconnected }
            catch { list.append(DTCEcuResult(addr: e.addr, name: e.name, state: .none, items: [])) }
        }
        dtcResults = list; dtcTime = Date(); dtcMsg = "Fertig."
    }

    // MARK: Labor: Wertesuche und Mitschnitt (nur lesende Dienste 22 xxxx)

    @Published private(set) var scanBusy = false
    @Published private(set) var scanMsg = ""
    @Published private(set) var scanResults: [String] = []
    private var scanParams: (group: String, from: Int, to: Int, targets: [Double])?
    private var scanStop = false

    @Published private(set) var traceOn = false
    @Published private(set) var traceCount = 0
    private var traceCfg: (group: String, dids: [String], interval: Double) = ("bms", [], 30)
    private var traceLast = Date.distantPast
    static var traceURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("mitschnitt.txt") }

    /// Sucht in einem DID-Bereich nach Antworten, die einen gesuchten Wert (Anzeige am Auto) enthalten.
    func startScan(group: String, from: String, to: String, targets: String) {
        let ts = targets.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }).compactMap { Double($0) }.filter { $0 > 0 }
        guard link.state == .ready else { scanMsg = "Erst mit dem Adapter verbinden."; return }
        if let sp = speed, sp > 5 { scanMsg = "Nur im Stand möglich."; return }
        guard !scanBusy else { return }
        guard let f = Int(from, radix: 16), let e = Int(to, radix: 16), !ts.isEmpty, ts.count <= 4, f >= 0, e >= f, e <= 0xFFFF, e - f <= 1024, Self.groups[group] != nil else {
            scanMsg = "Eingabe prüfen: Wert > 0 (bis zu 4, mit Leerzeichen getrennt), Hex-Bereich höchstens 1024 Kennungen."; return
        }
        scanParams = (group, f, e, ts); scanStop = false; scanBusy = true; scanResults = []; scanMsg = "Startet nach der laufenden Abfrage …"
        if sleeping { scanMsg = "Auto schläft – wird geweckt …"; wake() }
    }
    func stopScan() { scanStop = true }

    nonisolated static func scanMatches(_ b: [UInt8], targets: [Double]) -> (hits: [String], found: Int) {
        let factors: [Double] = [1, 0.1, 0.5, 0.25, 0.01, 2, 0.001, 0.002, 0.2, 0.05, 0.025, 0.04, 0.125, 4]
        var out: [String] = [], got = Set<Int>()
        func chk(_ v: Double, _ how: String) {
            guard v != 0 else { return }
            for (ti, t) in targets.enumerated() {
                for f in factors where abs(v * f - t) <= (t >= 50 ? 1.01 : 0.51) {
                    out.append("\(t): \(how)\(f != 1 ? " ×\(f)" : "") = \(Int(v))"); got.insert(ti); break
                }
            }
        }
        for i in 0..<b.count {
            chk(Double(b[i]), "Byte \(i)")
            if i + 1 < b.count {
                chk(Double(Int(b[i]) * 256 + Int(b[i + 1])), "16 Bit ab \(i)")
                let w = Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1])); if w < 0 { chk(Double(w), "16 Bit vorz. ab \(i)") }
            }
            if i + 3 < b.count { chk(Double(UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])), "32 Bit ab \(i)") }
        }
        return (out, got.count)
    }

    private func runScan() async throws {
        guard let sp = scanParams else { scanBusy = false; return }
        defer { scanBusy = false; scanParams = nil }
        try await setGroup(sp.group)
        _ = try await send("ATST40", timeout: 3)
        log("Suchlauf \(sp.group) \(String(format: "%04X–%04X", sp.from, sp.to)) nach \(sp.targets)")
        var answered = 0
        var res: [(n: Int, t: String)] = []
        for d in sp.from...sp.to {
            if scanStop || Task.isCancelled { break }
            let did = String(format: "%04X", d)
            scanMsg = "Suche \(did) (\(d - sp.from + 1)/\(sp.to - sp.from + 1)), Antworten: \(answered), Treffer: \(res.count)"
            let raw: String
            do { raw = try await send("22" + did, timeout: 2.5) } catch OBDError.disconnected { throw OBDError.disconnected } catch { continue }
            guard let b = Self.parse(raw, prefix: "62" + did), !b.isEmpty else { continue }
            answered += 1
            let hex = b.map { String(format: "%02X", $0) }.joined(separator: " ")
            log("DID \(did) → \(hex)")
            let m = Self.scanMatches(b, targets: sp.targets)
            if !m.hits.isEmpty {
                res.append((m.found, "\(did): " + m.hits.joined(separator: "; ") + "   [Rohdaten \(hex)]"))
                res.sort { $0.n > $1.n }
                scanResults = res.map { ($0.n > 1 ? "★ " : "") + $0.t }
            }
        }
        _ = try? await send("ATST32", timeout: 3)
        scanMsg = (scanStop ? "Abgebrochen. " : "Fertig. ") + "\(answered) Kennungen haben geantwortet, \(res.count) mit Treffer."
        if res.isEmpty { scanResults = ["Kein Treffer in diesem Bereich."] }
        scanStop = false
        group = ""    // Gruppe danach neu initialisieren
    }

    /// Mitschnitt: alle `interval` Sekunden eine Zeile mit Live-Werten und den gewählten DIDs, gespeichert in mitschnitt.txt
    func startTrace(group: String, dids: String, interval: Double) {
        let list = dids.uppercased().split(whereSeparator: { ", ;\n".contains($0) }).map(String.init).filter { $0.count == 4 && Int($0, radix: 16) != nil }
        guard link.state == .ready else { scanMsg = "Erst mit dem Adapter verbinden."; return }
        guard !list.isEmpty, list.count <= 40, Self.groups[group] != nil else { scanMsg = "Eingabe prüfen: 4-stellige Hex-DIDs, höchstens 40."; return }
        traceCfg = (group, list, max(10, interval)); traceLast = .distantPast; traceOn = true
        scanMsg = "Mitschnitt läuft."
        if sleeping { wake() }
    }
    func stopTrace() { traceOn = false; scanMsg = "Mitschnitt beendet." }
    func clearTrace() { try? FileManager.default.removeItem(at: Self.traceURL); traceCount = 0 }

    private func runTrace() async throws {
        traceLast = Date()
        let cfg = traceCfg
        try await setGroup(cfg.group); group = cfg.group
        var parts: [String] = []
        for d in cfg.dids {
            if !traceOn { break }
            let raw: String
            do { raw = try await send("22" + d, timeout: 2.5) } catch OBDError.disconnected { throw OBDError.disconnected } catch { parts.append("\(d)=–"); continue }
            if let b = Self.parse(raw, prefix: "62" + d), !b.isEmpty { parts.append("\(d)=" + b.map { String(format: "%02X", $0) }.joined()) } else { parts.append("\(d)=–") }
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let live = "v=\(fmt(speed, 0)) soc=\(fmt(soc, 1)) P=\(fmt(power, 1)) bt=\(fmt(batTemp, 1))"
        let line = "TRACE \(f.string(from: Date())) \(live) | " + parts.joined(separator: " ") + "\n"
        if let h = try? FileHandle(forWritingTo: Self.traceURL) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(to: Self.traceURL, atomically: true, encoding: .utf8) }
        traceCount += 1
    }

    // MARK: ELM327

    private func feed(_ s: String) {
        buf += s
        if buf.contains(">"), let w = waiter {
            waiter = nil
            let out = buf.replacingOccurrences(of: ">", with: "")
            buf = ""
            w.resume(returning: out)
        }
    }

    private func send(_ cmd: String, timeout: Double = 4) async throws -> String {
        buf = ""
        token += 1
        let t = token
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            waiter = c
            link.write(cmd + "\r")
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, self.token == t, let w = self.waiter else { return }
                self.waiter = nil
                w.resume(throwing: OBDError.timeout(cmd))
            }
        }
    }

    /// Antwort „62 xx xx <Daten>“ zerlegen (mehrzeilige ISO-TP-Antworten, ATH0/ATS0)
    nonisolated static func parse(_ raw: String, prefix: String) -> [UInt8]? {
        let up = raw.uppercased()
        for bad in ["NO DATA", "UNABLE", "ERROR", "?", "BUFFER FULL"] where up.contains(bad) { return nil }
        var lines: [String] = []
        for l in raw.components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
            var t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.uppercased().hasPrefix("SEARCHING") || t.uppercased().hasPrefix("BUS INIT") || t.uppercased().hasPrefix("STOPPED") { continue }
            if t.count >= 2, t[t.index(after: t.startIndex)] == ":" { t = String(t.dropFirst(2)) }   // „0:“ „1:“ …
            t = t.replacingOccurrences(of: " ", with: "")
            if t.count == 3 { continue }   // Längenzeile bei Mehrfachframes
            lines.append(t)
        }
        let joined = lines.joined().uppercased()
        guard let r = joined.range(of: prefix.uppercased()) else { return nil }
        let hex = Array(joined[r.upperBound...])
        var out: [UInt8] = []
        var i = 0
        while i + 1 < hex.count {
            guard let b = UInt8(String(hex[i...i + 1]), radix: 16) else { return nil }
            out.append(b); i += 2
        }
        return out
    }

    private static let atKeys = ["ATSP", "ATCP", "ATSH", "ATFCSH", "ATFCSD", "ATFCSM", "ATCRA", "ATST"]
    /// Stellt die AT-Einstellungen einer Gruppe ein – es werden nur Befehle gesendet, die sich gegenüber dem letzten Stand ändern.
    private func setGroup(_ g: String) async throws {
        let cmds = Self.groups[g] ?? []
        if let pn = cmds.first(where: { $0.hasPrefix("ATSP") }), atState["ATSP"] != pn { atState = [:] }   // Protokollwechsel: alles neu setzen
        for c in cmds {
            let k = Self.atKeys.first { c.hasPrefix($0) } ?? c
            if atState[k] == c { continue }
            let r = try await send(c, timeout: 3)
            atState[k] = r.uppercased().contains("OK") ? c : nil
        }
    }

    /// Abfrage mit Zeitüberschreitung ohne Abbruch der Schleife: bei ausbleibender Antwort wird die Verbindung zum Adapter neu
    /// synchronisiert (verspätete Antworten würden sonst allen folgenden Befehlen zugeordnet) und `nil` geliefert.
    /// Erst nach mehreren Zeitüberschreitungen in Folge wird die Schleife neu gestartet.
    private func query(_ cmd: String, timeout: Double = 2.5) async throws -> String? {
        do {
            let r = try await send(cmd, timeout: timeout)
            timeoutStreak = 0; qCount += 1
            return r
        } catch OBDError.timeout {
            timeoutStreak += 1; qTimeouts += 1
            log("Zeitüberschreitung bei \(cmd) (\(timeoutStreak))")
            if timeoutStreak >= 5 { throw OBDError.timeout(cmd) }
            try? await Task.sleep(nanoseconds: 300_000_000)         // verspätete Antwort abwarten
            for _ in 0..<3 {
                if let r = try? await send("ATE0", timeout: 1.5), r.uppercased().contains("OK") { break }
            }
            return nil
        }
    }

    /// Wartet im Schlafmodus, bis die App geöffnet wird (wake) oder – im Modus „alle 10 Min.“ – das Auto auf eine einzelne Anfrage antwortet.
    /// Gibt true zurück, wenn es weitergehen soll.
    private func sleepUntilWake() async throws -> Bool {
        wakeRequest = false
        var nextProbe = Date().addingTimeInterval(600)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if wakeRequest { wakeRequest = false; return true }
            if sleepMode == 2 { return true }
            if sleepMode == 1, Date() >= nextProbe {
                if group != "bms" { try await setGroup("bms"); group = "bms" }
                if let raw = try await query("22F40D"), Self.parse(raw, prefix: "62F40D") != nil { return true }
                nextProbe = Date().addingTimeInterval(600)
            }
        }
        return false
    }

    private static let groupOrder = ["bms", "motor", "drive", "e710", "hvac"]
    private var preciseBMS: Bool { UserDefaults.standard.integer(forKey: "id7bms") == 1 }
    /// Abfrageabstand in Durchläufen. Spannung, Ladestand und Akkutemperatur ändern sich langsam und werden sparsam abgefragt
    /// (die Leistung nutzt die zuletzt gemessene Spannung); in der Einstellung „Genau“ wie zuvor.
    private func interval(_ p: PID) -> Int {
        switch p.key {
        case "voltage": return preciseBMS ? 2 : 12
        case "soc": return preciseBMS ? 8 : (charging ? 10 : 25)
        case "batTemp": return preciseBMS ? 8 : (charging ? 20 : 60)
        case "rpm", "torque": return 4
        case "acPow": return tempVisible ? 6 : 120    // fürs Eco-Tempo reicht selten
        case "outT": return tempVisible ? 8 : 120     // ändert sich langsam; gleicher Takt wie die e710-Werte (weniger Protokollwechsel)
        default: return p.every
        }
    }
    /// Kilometerstand nur im Stand lesen: einmal nach der Verbindung und einmal nach jeder Fahrt
    private func odoWanted() -> Bool {
        guard Date() >= odoRetryAt, (speed ?? 99) < 1 else { return false }
        return odoStanding == nil || odoDirty
    }

    // MARK: Schleife

    func startLoop() {
        stopLoop()
        loop = Task { [weak self] in await self?.run() }
    }

    func stopLoop() {
        loop?.cancel(); loop = nil
        if let w = waiter { waiter = nil; w.resume(throwing: OBDError.disconnected) }
    }

    private func run() async {
        do {
            setStatus("Initialisiere Adapter …")
            for c in ["ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATAT1"] {
                let r = try await send(c, timeout: c == "ATZ" ? 6 : 3)
                log("\(c) → \(r.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            group = ""
            odoStanding = nil; odoDirty = false; timeoutStreak = 0
            var cycle = 0
            var skip: [String: Int] = [:], backoff: [String: Int] = [:]
            var cellNext = 0
            var idle = 0
            var quietSince: Date?
            wakeRequest = false
            while !Task.isCancelled {
                cycle += 1
                var got = 0
                if dtcJob { dtcJob = false; try await dtcScan(); group = ""; skip = [:] }
                if scanParams != nil, scanBusy { try await runScan(); skip = [:] }
                if traceOn, Date().timeIntervalSince(traceLast) >= traceCfg.interval { try await runTrace(); skip = [:] }
                // fällige Abfragen; je Steuergerät gebündelt (jeder Gruppenwechsel kostet mehrere AT-Befehle)
                var due: [PID] = []
                for p in Self.pids {
                    if p.key == "odo" { if odoWanted() { due.append(p) }; continue }
                    if cycle > 1 && cycle % interval(p) != 0 { continue }
                    if p.page == "temp" && !tempVisible { continue }
                    if let s = skip[p.key], s > 0 { skip[p.key] = s - 1; continue }
                    due.append(p)
                }
                let curG = group
                due = due.enumerated().sorted { x, y in
                    let rx = x.element.group == curG ? -1 : (Self.groupOrder.firstIndex(of: x.element.group) ?? 9)
                    let ry = y.element.group == curG ? -1 : (Self.groupOrder.firstIndex(of: y.element.group) ?? 9)
                    return (rx, x.offset) < (ry, y.offset)
                }.map { $0.element }
                for p in due {
                    if Task.isCancelled { return }
                    if group != p.group { try await setGroup(p.group); group = p.group }
                    let raw = try await query(p.cmd)
                    let prefix = String(format: "%02X", Int(p.cmd.prefix(2), radix: 16)! + 0x40) + p.cmd.dropFirst(2)
                    if let raw, let b = Self.parse(raw, prefix: prefix), let v = p.decode(b), v.isFinite {
                        values[p.key] = (v, Date()); backoff[p.key] = 0; got += 1
                        if p.key == "outT" { UserDefaults.standard.set([v, Date().timeIntervalSince1970], forKey: "id7outT") }
                        for a in p.also { if let av = a.decode(b), av.isFinite { values[a.key] = (av, Date()) } }
                        if p.key == "odo" { odoFails = 0; if (speed ?? 99) < 1 { odoStanding = v; odoDirty = false } }
                    } else if p.key == "odo" {
                        odoFails += 1
                        if odoFails >= 4 { odoFails = 0; odoRetryAt = Date().addingTimeInterval(600) }   // nicht verfügbar → selten erneut versuchen
                    } else if p.optional {
                        let cap = (p.key == "outT" || p.key == "acPow") ? 3 : max(1, 256 / p.every)
                        let nb = min(cap, max(1, (backoff[p.key] ?? 0) * 2))
                        backoff[p.key] = nb; skip[p.key] = nb
                    }
                }
                // Einzelzellen nur, solange die Zellenseite offen ist (8 Zellen pro Durchlauf)
                if cellsVisible {
                    if group != "bms" { try await setGroup("bms"); group = "bms" }
                    for _ in 0..<8 {
                        let did = String(format: "1E%02X", 0x40 + cellNext)
                        if let raw = try await query("22" + did), let b = Self.parse(raw, prefix: "62" + did), b.count >= 2 {
                            cells[cellNext] = Double(Int(b[0]) * 256 + Int(b[1])) / 1000 + 1
                        }
                        cellNext = (cellNext + 1) % 96
                    }
                }
                if got > 0 {
                    setStatus("Verbunden: \(link.deviceName) ✓")
                    idle = 0; quietSince = nil
                }
                else {
                    idle += 1
                    if quietSince == nil { quietSince = Date() }
                    if sleepMode != 2, !dtcJob, !scanBusy, let q = quietSince, Date().timeIntervalSince(q) > 90 {
                        // Ergebnisse sofort speichern und senden, nicht erst beim nächsten Aufwachen
                        if cur.km > 0 { finishTrip() }
                        if curCharge != nil { finishCharge() }
                        sleeping = true; setStatus("Auto schläft – Abfrage pausiert")
                        defer { sleeping = false }          // auch bei Abbruch oder Fehler während des Schlafens
                        let woke = try await sleepUntilWake()
                        quietSince = nil; idle = 0; skip = [:]
                        if woke { setStatus("Verbunden: \(link.deviceName) ✓") }
                        continue
                    }
                    setStatus("Verbunden – Auto antwortet nicht (Zündung/Ready?)")
                    try? await Task.sleep(nanoseconds: UInt64(min(idle, 5)) * 1_000_000_000)   // Auto schläft: seltener nachfragen
                }
            }
        } catch OBDError.disconnected {
            // Adapter weg – BLELink verbindet automatisch neu und startet die Schleife erneut
        } catch {
            log("Fehler: \(error)")
            setStatus("Adapter antwortet nicht – neuer Start …")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if link.state == .ready { startLoop() }
        }
    }
}


// MARK: Home Assistant (optional, nur wenn eine Webhook-URL eingetragen ist)
/// Hält die App kurz wach, damit ein Senden im Hintergrund noch fertig wird
@MainActor
private final class HABackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() { id = UIApplication.shared.beginBackgroundTask(withName: "ha") { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id); id = .invalid
    }
}

/// Gesendet werden nur Ergebnisse beendeter Fahrten und Ladevorgänge (keine Live-Werte)
extension OBDSession {
    static let haURLKey = "id7haurl"
    private static let haQueueKey = "id7haqueue"
    var haURL: URL? {
        let t = (UserDefaults.standard.string(forKey: Self.haURLKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let u = URL(string: t), let sc = u.scheme?.lowercased(), sc == "https" || sc == "http" else { return nil }
        return u
    }
    func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    func sendTripToHA(_ t: TripRecord) {
        guard haURL != nil else { return }
        var d: [String: Any] = ["type": "trip", "start": ISO8601DateFormatter().string(from: t.start),
                                "km": r1(t.km), "kWh": (t.kWh * 100).rounded() / 100, "maxSpeed": Int(t.maxSpeed.rounded())]
        if let c = t.avgCons { d["cons"] = r1(c) }
        if let r = t.regenShare { d["regenPct"] = Int((r * 100).rounded()) }
        if let e = t.effAvg { d["effPct"] = e }
        if let a = t.avgSpeed { d["avgSpeed"] = Int(a.rounded()) }
        queueForHA(d)
    }
    /// „Verbindung testen“ im Adapter-Tab: ohne Fahrzeugdaten, wird nicht vorgemerkt
    func testHA() {
        guard haURL != nil else { haStatus = "Keine gültige URL eingetragen"; return }
        let d = ["type": "test", "time": ISO8601DateFormatter().string(from: Date())]
        if let body = try? JSONSerialization.data(withJSONObject: d) { postToHA(body, queued: false) }
    }

    /// Noch nicht bestätigte Ergebnisse (höchstens 20), bleiben bis zu einer 2xx-Antwort gespeichert
    private var haQueue: [Data] {
        get { UserDefaults.standard.array(forKey: Self.haQueueKey) as? [Data] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(20)), forKey: Self.haQueueKey) }
    }
    func queueForHA(_ d: [String: Any]) {
        guard haURL != nil, let body = try? JSONSerialization.data(withJSONObject: d) else { return }
        haQueue.append(body)
        postToHA(body, queued: true)
    }
    func retryPendingHA() {
        for body in haQueue { postToHA(body, queued: true, isRetry: true) }
    }
    private func postToHA(_ body: Data, queued: Bool, isRetry: Bool = false) {
        guard let url = haURL else { return }
        if queued { guard haInFlight.insert(body).inserted else { return } }     // nie doppelt gleichzeitig
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = body
        let bg = HABackgroundTask()
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ok = (200..<300).contains(code)
            let error = err?.localizedDescription ?? "HTTP \(code)"
            Task { @MainActor [weak self] in
                self?.finishedHA(body, queued: queued, isRetry: isRetry, error: ok ? nil : error)
                bg.end()
            }
        }.resume()
    }
    private func finishedHA(_ body: Data, queued: Bool, isRetry: Bool, error: String?) {
        if queued {
            haInFlight.remove(body)
            if error == nil { haQueue.removeAll { $0 == body } }
        }
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        haStatus = error.map { "Fehler \(f.string(from: Date())): " + $0 } ?? "Gesendet \(f.string(from: Date())) ✓"
        if error == nil && !isRetry { retryPendingHA() }         // Verbindung steht: Liegengebliebenes nachholen
    }
}
