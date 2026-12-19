import Foundation

/// Fehlerspeicher lesen (nur UDS-Dienst 19 02 – nichts wird geschrieben oder gelöscht).
struct DTCEcu { let addr: String, name: String, init_: [String] }

func dtcMeb(_ a: String) -> [String] { ["ATSP7", "ATCP17", "ATSHFC00" + a, "ATFCSH17FC00" + a, "ATCRA17FE00" + a, "ATFCSD300000", "ATFCSM1"] }
func dtc11(_ h: String, _ rx: String) -> [String] { ["ATSP6", "ATSH" + h, "ATFCSH" + h, "ATCRA" + rx, "ATFCSD300000", "ATFCSM1"] }

let dtcEcus: [DTCEcu] = [
    DTCEcu(addr: "7B", name: "Batterie (BMS)", init_: dtcMeb("7B")),
    DTCEcu(addr: "7C", name: "Elektrischer Antrieb", init_: dtcMeb("7C")),
    DTCEcu(addr: "76", name: "Fahrzeug / Kombi (0x76)", init_: dtcMeb("76")),
    DTCEcu(addr: "B9", name: "DC/DC-Wandler", init_: dtcMeb("B9")),
    DTCEcu(addr: "710", name: "Bordnetz / Energie (0x710)", init_: dtc11("710", "77A")),
    DTCEcu(addr: "744", name: "Ladegerät (OBC)", init_: dtc11("744", "7AE")),
    DTCEcu(addr: "746", name: "Klimaanlage", init_: dtc11("746", "7B0")),
    DTCEcu(addr: "70E", name: "Komfort / Front (0x70E)", init_: dtc11("70E", "778")),
    DTCEcu(addr: "767", name: "Notruf / eCall", init_: dtc11("767", "7D1"))
]

struct DTCItem: Identifiable {
    let id = UUID()
    let code: String, hex: String, state: String, active: Bool, noFault: Bool, status: String
    var level: Int { rate.level }      // 2 = kritisch (rot), 1 = weniger kritisch (orange)
    var info: String {
        let parts = code.split(separator: "-").map(String.init)
        guard parts.count == 2 else { return "" }
        if let base = dtcTXT[parts[0]] { return base + (dtcFTB[parts[1]].map { " – " + $0 } ?? "") }
        return "Herstellerspezifischer VW-Code, keine öffentliche Beschreibung."
    }
    var addr = ""
    var rate: (level: Int, text: String) {
        let base = String(code.prefix(5))
        let crit: Set<String> = ["P0AA6", "P0AA1", "P0AA4", "P0A0D", "P0A0E", "P0A80", "P0A95", "P0AFA", "P0AFB"]
        if crit.contains(base) { return (2, "Kritisch: Hochvolt-Sicherheit bzw. Batterie betroffen. Bei Warnung im Kombiinstrument nicht weiterfahren oder laden, sondern prüfen lassen.") }
        if active && ["7B", "7C", "B9"].contains(addr) { return (2, "Kritisch: im Moment aktiver Fehler in Batterie, Antrieb oder DC/DC-Wandler. Bald prüfen lassen.") }
        if active { return (1, "Weniger kritisch: im Moment aktiv. Prüfen lassen, wenn er bleibt.") }
        if state == "Warnleuchte" { return (2, "Kritisch: Warnleuchte war angefordert. Prüfen lassen.") }
        if state == "früher aufgetreten" { return (1, "Weniger kritisch: trat seit dem letzten Löschen mindestens einmal auf, ist aktuell nicht aktiv.") }
        return (1, "Weniger kritisch: gespeichert, aktuell nicht aktiv. Wenn er wiederkommt, prüfen lassen.")
    }
}

struct DTCEcuResult: Identifiable {
    enum State { case ok, notSupported, none }
    let id = UUID()
    let addr: String, name: String, state: State, items: [DTCItem]
    var faults: [DTCItem] { items.filter { !$0.noFault } }
}

enum DTCDecode {
    private static func hx(_ n: Int, _ w: Int = 2) -> String { String(format: "%0\(w)X", n) }

    static func item(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ st: UInt8, addr: String) -> DTCItem {
        let sae = String(["P", "C", "B", "U"][Int(b0 >> 6)]) + String((b0 >> 4) & 3) + hx(Int(b0 & 15), 1) + hx(Int(b1))
        let code = sae + "-" + hx(Int(b2))
        let s = Int(st)
        var (t, act, nf): (String, Bool, Bool) = ("kein Fehler", false, true)
        // Statusbyte nach ISO 14229: Bit0 Test fehlgeschlagen, 2 vorgemerkt, 3 bestätigt, 5 seit Löschen fehlgeschlagen, 7 Warnleuchte; Bit 4/6 = „Test nicht abgeschlossen“ (kein Fehler)
        if s & 0x03 != 0 { (t, act, nf) = ("aktiv", true, false) }
        else if s & 0x08 != 0 { (t, act, nf) = ("gespeichert", false, false) }
        else if s & 0x04 != 0 { (t, act, nf) = ("vorgemerkt", false, false) }
        else if s & 0x20 != 0 { (t, act, nf) = ("früher aufgetreten", false, false) }
        else if s & 0x80 != 0 { (t, act, nf) = ("Warnleuchte", false, false) }
        else { (t, act, nf) = ("kein Fehler", false, true) }
        var it = DTCItem(code: code, hex: "0x" + hx(Int(b0)) + hx(Int(b1)) + hx(Int(b2)), state: t, active: act, noFault: nf, status: "0x" + hx(s))
        it.addr = addr
        return it
    }

    static func parse(_ raw: String, ecu: DTCEcu) -> DTCEcuResult {
        if let b = OBDSession.parse(raw, prefix: "5902"), b.count >= 1 {
            var items: [DTCItem] = []
            var i = 1
            while i + 3 < b.count {
                if !(b[i] == 0xAA && b[i + 1] == 0xAA && b[i + 2] == 0xAA) { items.append(item(b[i], b[i + 1], b[i + 2], b[i + 3], addr: ecu.addr)) }
                i += 4
            }
            return DTCEcuResult(addr: ecu.addr, name: ecu.name, state: .ok, items: items)
        }
        let hexOnly = raw.uppercased().filter { "0123456789ABCDEF".contains($0) }
        if hexOnly.contains("7F19") { return DTCEcuResult(addr: ecu.addr, name: ecu.name, state: .notSupported, items: []) }
        return DTCEcuResult(addr: ecu.addr, name: ecu.name, state: .none, items: [])
    }
}
