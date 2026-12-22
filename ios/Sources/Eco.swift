import Foundation

/// Verbrauch/100 km = 100·(a·v + c·v³ + P_neben)/v. a (Rollwiderstand) und c (Luftwiderstand) werden per gewichteter
/// Kleinste-Quadrate-Anpassung aus gleichmäßigen Fahrphasen gelernt, P_neben (Klima, Heizung, Bordnetz) im Stand gemessen.
///
/// Das rein sparsamste Tempo läge beim ID.7 bei etwa 40 km/h – als Empfehlung unbrauchbar. Das Eco-Tempo gewichtet deshalb
/// auch die Zeit (je Straßentyp als „Zeitwert“ in kW): minimiert wird a + c·v² + (P_neben + P_zeit)/v, also
/// v = ((P_neben + P_zeit) / 2c)^(1/3). Mehr Nebenverbrauch → etwas höheres Tempo. Ein bekanntes Tempolimit deckelt das Ergebnis.
enum Road: String, CaseIterable {
    case stadt, land, bahn
    var range: ClosedRange<Int> { switch self { case .stadt: return 30...50; case .land: return 70...100; case .bahn: return 100...130 } }
    /// „Zeitwert“ in kW: ergibt ohne Nebenverbraucher-Zuschlag rund 47 / 83 / 115 km/h
    var timePower: Double { switch self { case .stadt: return 0.6; case .land: return 8; case .bahn: return 23 } }
}

struct EcoModel: Codable {
    var S: [Double] = [0, 0, 0, 0, 0]
    var paux: Double? = nil
    var pn = 0
    var n = 0
    var acBase: Double? = nil    // Kompressorleistung bei der letzten Standmessung

    static let priorA = 0.069, priorC = 7.9e-6, priorP = 1.0

    init() { for v in [50.0, 100, 150] { add(v, Self.priorA * v + Self.priorC * v * v * v, 40) } }

    mutating func add(_ v: Double, _ y: Double, _ w: Double) {
        let v2 = v * v
        S[0] += w * v2; S[1] += w * v2 * v2; S[2] += w * v2 * v2 * v2; S[3] += w * v * y; S[4] += w * v2 * v * y
    }

    /// Nebenverbraucher in kW: Standmessung, korrigiert um die seitherige Änderung der Kompressorleistung
    func aux(ac: Double?) -> Double {
        let base = paux.map { max(0, $0) } ?? Self.priorP
        guard let ac, let ab = acBase else { return base }
        return min(12, max(0.2, base + ac - ab))
    }

    /// v in km/h, pw in kW (positiv = Verbrauch), ac = Kompressorleistung; wird jede Sekunde aufgerufen. `recent` hält die letzten 4 Tempi.
    mutating func learn(v: Double, pw: Double, ac: Double?, recent: inout [Double]) {
        if v < 1 {
            if pw >= 0 && pw <= 15 {
                paux = paux.map { $0 + (pw - $0) * 0.05 } ?? pw; pn += 1
                acBase = ac                                         // gehört zur aktuellen Standmessung; nil = Kompressor aus/unbekannt
            }
            recent.removeAll(); return
        }
        recent.append(v); if recent.count > 4 { recent.removeFirst() }
        if recent.count < 4 || v < 25 || pw < -15 { return }       // auch leichtes Gefälle mitlernen, sonst zählt nur bergauf
        if abs(v - recent[0]) / 3 / 3.6 > 0.25 { return }          // nur gleichmäßige Fahrt
        let y = pw - aux(ac: ac)
        if y < -20 || y > 80 { return }
        for i in 0..<5 { S[i] *= 0.9997 }
        add(v, y, 1); n += 1
    }

    var coeffs: (a: Double, c: Double) {
        var a = Self.priorA, c = Self.priorC
        let det = S[0] * S[2] - S[1] * S[1]
        if det > 0 {
            let a1 = (S[3] * S[2] - S[1] * S[4]) / det, c1 = (S[0] * S[4] - S[1] * S[3]) / det
            // Nur physikalisch plausible Werte für den ID.7 (Gegenwind oder nur ein gefahrenes Tempo verzerren sonst die Anpassung).
            // Wird c begrenzt, passt a dazu neu an.
            if a1.isFinite && c1.isFinite {
                c = min(1.1e-5, max(6e-6, c1))
                a = min(0.11, max(0.045, (S[3] - c * S[1]) / S[0]))
            }
        }
        return (a, c)
    }
}

/// Straßentyp aus dem Tempoverlauf (gleitender Mittelwert ~1 min, höchstes Tempo der letzten ~1,5 min)
struct RoadDetector {
    var ema = 0.0, vmax = 0.0
    var manual: Road? = {
        UserDefaults.standard.string(forKey: "id7road").flatMap { Road(rawValue: $0) }
    }()

    mutating func tick(_ v: Double, dt: Double) {
        guard v > 0.5 else { return }
        if ema == 0 { ema = v; vmax = v }     // Start mitten in der Fahrt: nicht erst eine Minute lang „Stadt“ annehmen
        ema += (v - ema) * min(1, dt / 60)
        vmax = v >= vmax ? v : vmax + (v - vmax) * min(1, dt / 90)
    }
    var auto: Road { ema >= 95 || (ema >= 80 && vmax >= 115) ? .bahn : ema >= 60 ? .land : .stadt }
    var gps: Road? = nil
    var gpsLimit: Int? = nil
    /// Tempolimit aus der Karte, nur solange der Straßentyp per GPS bestimmt wird
    var limit: Int? { viaGPS ? gpsLimit : nil }
    var current: Road { manual ?? gps ?? auto }
    var viaGPS: Bool { manual == nil && gps != nil }

    /// Antippen: auto → Stadt → Landstraße → Autobahn → auto
    mutating func cycle() {
        switch manual {
        case nil: manual = .stadt
        case .stadt: manual = .land
        case .land: manual = .bahn
        case .bahn: manual = nil
        }
        UserDefaults.standard.set(manual?.rawValue ?? "", forKey: "id7road")
    }
}

// MARK: Eco-Zustand für die Anzeige

extension Road {
    var short: String { switch self { case .stadt: return "Stadt"; case .land: return "Landstraße"; case .bahn: return "Autobahn" } }
    var icon: String { switch self { case .stadt: return "building.2.fill"; case .land: return "tree.fill"; case .bahn: return "road.lanes" } }
    /// Sichtbarer Bereich der Skala in km/h
    var window: ClosedRange<Double> { switch self { case .stadt: return 0...80; case .land: return 30...130; case .bahn: return 60...170 } }
}

enum EcoHint: Equatable { case idle, ok, slower(Int) }

struct EcoState {
    let vopt: Int
    let eff: Int?
    let green: ClosedRange<Int>      // Effizienz ≥ 92 %
    let yellow: ClosedRange<Int>     // Effizienz ≥ 80 %
    let costOpt: Double              // kWh/100 km beim Eco-Tempo
    let costNow: Double?             // kWh/100 km laut Modell beim aktuellen Tempo
    let aux: Double                  // Nebenverbraucher in kW
    let hint: EcoHint
}

extension EcoModel {
    /// Effizienz = Verbrauch beim Eco-Tempo / Verbrauch beim aktuellen Tempo (langsamer als Eco-Tempo zählt als 100 %)
    func state(road: Road, limit: Int?, ac: Double?, speed: Double?) -> EcoState {
        let m = coeffs                                            // Kleinste-Quadrate-Lösung nur einmal pro Aufruf
        let p = aux(ac: ac)
        func c(_ v: Double) -> Double { 100 * (m.a * v + m.c * v * v * v + p) / v }
        let ideal = cbrt((p + road.timePower) / (2 * m.c))
        var best = min(road.range.upperBound, max(road.range.lowerBound, Int((ideal / 5).rounded()) * 5))
        if let l = limit, l >= 20 { best = min(best, l) }
        let bc = c(Double(best))
        func eff(_ v: Double) -> Double { v <= Double(best) ? 100 : min(100, bc / c(v) * 100) }
        let lo = max(5, Int(road.window.lowerBound)), hi = Int(road.window.upperBound)
        func zone(_ level: Double) -> ClosedRange<Int> {
            var b = best
            while b + 1 <= hi && eff(Double(b + 1)) >= level { b += 1 }
            return min(lo, b)...b
        }
        let green = zone(92), yellow = zone(80)
        var effNow: Int? = nil, costNow: Double? = nil
        var hint = EcoHint.idle
        if let v = speed, v >= 20 {
            effNow = Int(eff(v).rounded()); costNow = c(v)
            if v > Double(green.upperBound) + 1 { hint = .slower(max(5, Int(((v - Double(best)) / 5).rounded()) * 5)) }
            else { hint = .ok }
        }
        return EcoState(vopt: best, eff: effNow, green: green, yellow: yellow, costOpt: bc, costNow: costNow, aux: p, hint: hint)
    }
}

/// Lernt die tatsächliche Gleichstrom-Ladeleistung des Autos je Ladestand/Akkutemperatur (Maximum je Feld) und korrigiert damit die Schätzung.
struct ChargeLearner: Codable {
    struct Bin: Codable { var soc: Double; var temp: Double; var kW: Double; var n: Int }
    var bins: [String: Bin] = [:]

    var points: Int { bins.values.filter { $0.n >= 10 }.count }

    /// Vom Fahrer abgelesene Werte der Fahrzeuganzeige „Schnellladefähigkeit“
    struct CarValue: Codable { var soc: Double; var temp: Double; var kW: Double }
    var car: [CarValue]?

    mutating func addCarValue(soc: Double, temp: Double, kW: Double) {
        guard (5...250).contains(kW) else { return }
        var list = car ?? []
        list.removeAll { abs($0.soc - soc) < 5 && abs($0.temp - temp) < 2 }     // neuer Wert ersetzt den alten
        list.append(CarValue(soc: soc, temp: temp, kW: kW))
        car = Array(list.suffix(60))
    }

    mutating func record(soc: Double, temp: Double, kW: Double) {
        guard kW >= 25, kW <= 250, (0...100).contains(soc), (-30...70).contains(temp) else { return }   // nur Gleichstrom-Laden
        let key = "\(Int(soc / 5))_\(Int((temp / 5).rounded(.down)))"
        var b = bins[key] ?? Bin(soc: Double(Int(soc / 5)) * 5 + 2.5, temp: (temp / 5).rounded(.down) * 5 + 2.5, kW: 0, n: 0)
        b.n += 1
        b.kW = b.n == 1 ? kW : max(b.kW, kW)
        bins[key] = b
    }

    /// Am Auto abgelesene Vergleichswerte, die die App von Anfang an kennt
    static let known = [CarValue(soc: 74.8, temp: 9, kW: 33), CarValue(soc: 73.9, temp: 11, kW: 37)]

    private func weight(_ c: CarValue, _ soc: Double, _ temp: Double) -> Double {
        let ds = (soc - c.soc) / 15, dt = (temp - c.temp) / 7
        let w = exp(-(ds * ds + dt * dt) / 2)
        return w < 0.05 ? 0 : w
    }

    /// Ablesungen mit ihrem Gewicht an dieser Stelle. Eigene verdrängen die fest eingebauten, je näher sie liegen.
    private func weighted(_ soc: Double, _ temp: Double) -> [(CarValue, Double)] {
        let own = (car ?? []).map { ($0, weight($0, soc, temp)) }
        let free = max(0, 1 - own.reduce(0) { $0 + $1.1 })
        return own + Self.known.map { ($0, weight($0, soc, temp) * free) }
    }

    /// Wie gut ist diese Stelle durch abgelesene Werte belegt (0 = gar nicht)
    func support(soc: Double, temp: Double) -> Double { weighted(soc, temp).reduce(0) { $0 + $1.1 } }

    /// Korrektur in kW zur Grundschätzung `prior`
    func correction(soc: Double, temp: Double, prior: (Double, Double) -> Double) -> Double {
        // Laden an der Säule ist nur eine Untergrenze (die Säule kann schwächer sein als das Auto)
        var sw = 0.0, sr = 0.0
        for b in bins.values where b.n >= 10 {
            let ds = (soc - b.soc) / 7, dt = (temp - b.temp) / 6
            let w = exp(-(ds * ds + dt * dt) / 2)
            if w < 0.05 { continue }
            let p = prior(b.soc, b.temp)
            sw += w; sr += w * max(0, min(0.6 * p, b.kW - p))
        }
        let learned = sw > 0 ? sr / sw * (sw / (sw + 1)) : 0
        // abgelesene Werte als Verhältnis zur Tabelle: ein Fehler bei Kälte überträgt sich nicht 1:1 auf Wärme
        var cw = 0.0, cr = 0.0
        for (c, w) in weighted(soc, temp) where w > 0 {
            cw += w; cr += w * log(max(0.4, min(2.5, c.kW / prior(c.soc, c.temp))))
        }
        guard cw > 0 else { return learned }
        let a = min(1, cw)
        let read = prior(soc, temp) * (exp(a * cr / cw) - 1)
        return learned > 0 ? max(read, learned) : read     // gemessene Leistung hebt nur an
    }
}

/// Grundwerte der Schnellladefähigkeit in kW je Akkutemperatur und Ladestand (dazwischen linear).
/// Die Zeilen 0 und 10 °C passen zu Ablesungen am Auto; 30 °C ist an eine veröffentlichte Ladekurve angelehnt;
/// -10 und 20 °C sind interpolierte Annahmen.
enum ChargeTable {
    static let socs: [Double] = [10, 25, 30, 45, 60, 75, 90]
    static let temps: [Double] = [-10, 0, 10, 20, 30]
    static let values: [[Double]] = [
        [25, 23, 22, 18, 14, 10, 8],
        [50, 47, 45, 38, 28, 20, 12],
        [85, 78, 75, 65, 48, 35, 20],
        [135, 135, 128, 105, 85, 65, 40],
        [170, 175, 165, 130, 110, 90, 60],
    ]

    private static func cell(_ x: Double, _ axis: [Double]) -> (Int, Double) {
        let v = max(axis[0], min(axis[axis.count - 1], x))
        let i = min(axis.count - 2, max(0, (axis.lastIndex { $0 <= v }) ?? 0))
        return (i, (v - axis[i]) / (axis[i + 1] - axis[i]))
    }

    static func kW(soc: Double, temp: Double) -> Double {
        let (i, ft) = cell(temp, temps), (j, fs) = cell(soc, socs)
        let low = values[i][j] * (1 - fs) + values[i][j + 1] * fs
        let high = values[i + 1][j] * (1 - fs) + values[i + 1][j + 1] * fs
        return low * (1 - ft) + high * ft
    }
}
