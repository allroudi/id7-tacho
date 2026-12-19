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
