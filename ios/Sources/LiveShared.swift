import Foundation
import ActivityKit

/// Geteilt zwischen App und Widget-Erweiterung (Live Activity).
struct TachoAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speed: Int?          // km/h
        var power: Double?       // kW, negativ = Rekuperation
        var soc: Int?            // %
        var rangeKm: Int?
        var hint: Int            // 0 idle, 1 ok, 2 langsamer, 3 schneller
        var delta: Int           // km/h Abweichung zum Eco-Tempo
        var eff: Int?            // Effizienz %
        var ecoSpeed: Int?
        var connected: Bool
    }
    var name: String = "ID.7"
}
