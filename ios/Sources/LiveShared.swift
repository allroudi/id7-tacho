import Foundation
import ActivityKit

/// Geteilt zwischen App und Widget-Erweiterung (Live Activity).
struct TachoAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speed: Int?          // km/h
        var power: Double?       // kW, negativ = Rekuperation
        var soc: Int?            // %
        var rangeKm: Int?
        var hint: Int            // 0 idle, 1 ok, 2 langsamer
        var delta: Int           // km/h Abweichung zum Eco-Tempo
        var eff: Int?            // Effizienz %
        var ecoSpeed: Int?
        var connected: Bool
        var cons: Double? = nil  // Ø kWh/100 km der laufenden Fahrt
        var fast: Int? = nil     // mögliche Schnellladeleistung kW (≈); beim Laden die echte Ladeleistung
        var charging: Bool? = nil
        var batTemp: Int? = nil  // Akkutemperatur °C
    }
    var name: String = "ID.7"
}
