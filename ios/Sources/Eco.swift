import Foundation

/// Eco-Tempo: Verbrauch/100 km = 100·(a·v + c·v³ + P_grund)/v. a (Rollwiderstand) und c (Luftwiderstand)
/// werden per gewichteter Kleinste-Quadrate-Anpassung aus gleichmäßigen Fahrphasen gelernt.
enum Road: String, CaseIterable {
    case stadt, land, bahn
    var name: String { switch self { case .stadt: return "Stadt"; case .land: return "Landstraße"; case .bahn: return "Autobahn" } }
    var range: ClosedRange<Int> { switch self { case .stadt: return 30...50; case .land: return 60...100; case .bahn: return 100...150 } }
}

struct EcoModel: Codable {
    var S: [Double] = [0, 0, 0, 0, 0]
    var paux: Double? = nil
    var pn = 0
    var n = 0

    static let priorA = 0.069, priorC = 7.9e-6, priorP = 1.0

    init() { for v in [50.0, 100, 150] { add(v, Self.priorA * v + Self.priorC * v * v * v, 40) } }

    mutating func add(_ v: Double, _ y: Double, _ w: Double) {
        let v2 = v * v
        S[0] += w * v2; S[1] += w * v2 * v2; S[2] += w * v2 * v2 * v2; S[3] += w * v * y; S[4] += w * v2 * v * y
    }

    /// v in km/h, pw in kW (positiv = Verbrauch); wird jede Sekunde aufgerufen. `recent` hält die letzten 4 Tempi.
    mutating func learn(v: Double, pw: Double, recent: inout [Double]) {
        if v < 1 {
            if pw >= 0 && pw <= 15 { paux = paux.map { $0 + (pw - $0) * 0.02 } ?? pw; pn += 1 }
            recent.removeAll(); return
        }
        recent.append(v); if recent.count > 4 { recent.removeFirst() }
        if recent.count < 4 || v < 25 || pw < 0 { return }
        if abs(v - recent[0]) / 3 / 3.6 > 0.25 { return }          // nur gleichmäßige Fahrt
        let y = pw - (paux ?? Self.priorP)
        if y < -1 || y > 80 { return }
        for i in 0..<5 { S[i] *= 0.9997 }
        add(v, y, 1); n += 1
    }

    var coeffs: (a: Double, c: Double, p: Double) {
        var a = Self.priorA, c = Self.priorC
        let det = S[0] * S[2] - S[1] * S[1]
        if det > 0 {
            let a1 = (S[3] * S[2] - S[1] * S[4]) / det, c1 = (S[0] * S[4] - S[1] * S[3]) / det
            if a1.isFinite && c1.isFinite { a = min(0.2, max(0.02, a1)); c = min(3e-5, max(2e-6, c1)) }
        }
        return (a, c, paux.map { max(0, $0) } ?? Self.priorP)
    }

    /// Verbrauch in kWh/100 km bei Tempo v
    func cost(_ v: Double) -> Double { let m = coeffs; return 100 * (m.a * v + m.c * v * v * v + m.p) / v }

    /// Bestes Tempo innerhalb des Straßentyps und Effizienz (in %) des aktuellen Tempos
    func info(road: Road, speed: Double?) -> (vopt: Int, eff: Int?) {
        var best = road.range.lowerBound, bc = Double.infinity
        for x in road.range { let c = cost(Double(x)); if c < bc { bc = c; best = x } }
        var eff: Int? = nil
        if let v = speed, v >= 20 { eff = min(100, Int((bc / cost(v) * 100).rounded())) }
        return (best, eff)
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
        ema += (v - ema) * min(1, dt / 60)
        vmax = v >= vmax ? v : vmax + (v - vmax) * min(1, dt / 90)
    }
    var auto: Road { ema >= 95 || (ema >= 80 && vmax >= 115) ? .bahn : ema >= 60 ? .land : .stadt }
    var gps: Road? = nil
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

enum EcoHint: Equatable { case idle, ok, slower(Int), faster(Int) }

struct EcoState {
    let vopt: Int
    let eff: Int?
    let green: ClosedRange<Int>      // Effizienz ≥ 92 %
    let yellow: ClosedRange<Int>     // Effizienz ≥ 80 %
    let costOpt: Double              // kWh/100 km beim Eco-Tempo
    let costNow: Double?             // kWh/100 km laut Modell beim aktuellen Tempo
    let hint: EcoHint
}

extension EcoModel {
    func state(road: Road, speed: Double?) -> EcoState {
        let m = coeffs                                            // Kleinste-Quadrate-Lösung nur einmal pro Aufruf
        func c(_ v: Double) -> Double { 100 * (m.a * v + m.c * v * v * v + m.p) / v }
        var best = road.range.lowerBound, bc = Double.infinity
        for x in road.range { let k = c(Double(x)); if k < bc { bc = k; best = x } }
        func eff(_ v: Double) -> Double { min(100, bc / c(v) * 100) }
        let lo = max(5, Int(road.window.lowerBound)), hi = Int(road.window.upperBound)
        func zone(_ limit: Double) -> ClosedRange<Int> {
            var a = best, b = best
            while b + 1 <= hi && eff(Double(b + 1)) >= limit { b += 1 }
            while a - 1 >= lo && eff(Double(a - 1)) >= limit { a -= 1 }
            return a...b
        }
        let green = zone(92), yellow = zone(80)
        var effNow: Int? = nil, costNow: Double? = nil
        var hint = EcoHint.idle
        if let v = speed, v >= 20 {
            effNow = Int(eff(v).rounded()); costNow = c(v)
            func r5(_ x: Double) -> Int { max(5, Int((x / 5).rounded(.up)) * 5) }
            if v > Double(green.upperBound) + 1 { hint = .slower(r5(v - Double(green.upperBound))) }
            else if v < Double(green.lowerBound) - 1 && eff(v) < 92 && road != .stadt { hint = .faster(r5(Double(green.lowerBound) - v)) }   // nur bei schlechter Effizienz, nie in der Stadt / im Stau
            else if v < Double(green.lowerBound) - 1 { hint = .ok }
            else { hint = .ok }
        }
        return EcoState(vopt: best, eff: effNow, green: green, yellow: yellow, costOpt: bc, costNow: costNow, hint: hint)
    }
}

/// Lernt die tatsächliche Gleichstrom-Ladeleistung des Autos je Ladestand/Akkutemperatur (Maximum je Feld) und korrigiert damit die Schätzung.
struct ChargeLearner: Codable {
    struct Bin: Codable { var soc: Double; var temp: Double; var kW: Double; var n: Int }
    var bins: [String: Bin] = [:]

    var points: Int { bins.values.filter { $0.n >= 10 }.count }

    mutating func record(soc: Double, temp: Double, kW: Double) {
        guard kW >= 25, kW <= 250, (0...100).contains(soc), (-30...70).contains(temp) else { return }   // nur Gleichstrom-Laden
        let key = "\(Int(soc / 5))_\(Int((temp / 5).rounded(.down)))"
        var b = bins[key] ?? Bin(soc: Double(Int(soc / 5)) * 5 + 2.5, temp: (temp / 5).rounded(.down) * 5 + 2.5, kW: 0, n: 0)
        b.n += 1
        b.kW = b.n == 1 ? kW : max(b.kW, kW)
        bins[key] = b
    }

    /// Korrektur in kW zur Grundschätzung `prior` und ihr Gewicht (0…1)
    func correction(soc: Double, temp: Double, prior: (Double, Double) -> Double) -> Double {
        var sw = 0.0, sr = 0.0
        for b in bins.values where b.n >= 10 {
            let ds = (soc - b.soc) / 7, dt = (temp - b.temp) / 6
            let w = exp(-(ds * ds + dt * dt) / 2)
            if w < 0.05 { continue }
            let p = prior(b.soc, b.temp)
            let r = max(-0.6 * p, min(0.6 * p, b.kW - p))
            sw += w; sr += w * r
        }
        return sw > 0 ? sr / sw * (sw / (sw + 1)) : 0
    }
}
