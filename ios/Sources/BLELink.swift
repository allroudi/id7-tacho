import CoreBluetooth
import Foundation

/// Bluetooth-LE-Verbindung zum OBD-Adapter (z. B. vLinker / „IOS-Vlink“).
/// Merkt sich den zuletzt benutzten Adapter und verbindet sich automatisch wieder:
/// `CBCentralManager.connect` hat kein Zeitlimit – iOS baut die Verbindung auf,
/// sobald der Adapter in Reichweite ist (auch wenn die App im Hintergrund liegt).
final class BLELink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum State: String { case off = "Bluetooth aus", idle = "Bereit", scanning = "Suche Adapter …", connecting = "Verbinde …", ready = "Verbunden" }

    @Published var state: State = .idle
    @Published var deviceName: String = UserDefaults.standard.string(forKey: "adapterName") ?? ""
    @Published var found: [CBPeripheral] = []

    var onData: ((String) -> Void)?
    var onReady: (() -> Void)?
    var onLost: (() -> Void)?
    var onLog: ((String) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private let kUUID = "adapterUUID", kName = "adapterName"

    // Gleiche Kandidaten wie in der Web-App
    private static func u(_ n: String) -> CBUUID { CBUUID(string: n) }
    private let candidates: [(svc: CBUUID, rx: CBUUID, tx: CBUUID)] = [
        (CBUUID(string: "FFF0"), CBUUID(string: "FFF1"), CBUUID(string: "FFF2")),
        (CBUUID(string: "FFE0"), CBUUID(string: "FFE1"), CBUUID(string: "FFE1")),
        (CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"), CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"), CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F")),
        (CBUUID(string: "18F0"), CBUUID(string: "2AF0"), CBUUID(string: "2AF1"))
    ]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionRestoreIdentifierKey: "id7tacho.central"])
    }

    private func log(_ s: String) { onLog?(s) }

    // MARK: Steuerung

    /// Gespeicherten Adapter vergessen und neu suchen (Auswahlliste).
    func forgetAndRescan() {
        disconnect()
        UserDefaults.standard.removeObject(forKey: kUUID)
        UserDefaults.standard.removeObject(forKey: kName)
        deviceName = ""
        found = []
        startAuto()
    }

    func disconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil; rx = nil; tx = nil
        central.stopScan()
        state = .idle
    }

    func startAuto() {
        guard central.state == .poweredOn else { state = central.state == .poweredOff ? .off : .idle; return }
        if let s = UserDefaults.standard.string(forKey: kUUID), let id = UUID(uuidString: s),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            log("Gespeicherten Adapter gefunden: \(p.name ?? s)")
            connect(p)
        } else if let p = central.retrieveConnectedPeripherals(withServices: candidates.map { $0.svc }).first(where: { matchesName($0.name) }) {
            connect(p)
        } else {
            scan()
        }
    }

    func connect(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting
        if let n = p.name, !n.isEmpty { deviceName = n }
        central.connect(p, options: nil)   // wartet unbegrenzt, bis der Adapter erreichbar ist
    }

    private func scan() {
        state = .scanning
        found = []
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func matchesName(_ n: String?) -> Bool {
        guard let n = n?.lowercased(), !n.isEmpty else { return false }
        if let saved = UserDefaults.standard.string(forKey: kName)?.lowercased(), !saved.isEmpty { return n == saved }
        return n.contains("vlink") || n.contains("vlinker") || n.contains("obd") || n.contains("veepeak") || n.contains("elm")
    }

    func write(_ s: String) {
        guard let p = peripheral, let c = tx, let d = s.data(using: .utf8) else { return }
        let type: CBCharacteristicWriteType = c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let step = max(20, min(p.maximumWriteValueLength(for: type), 180))
        var i = 0
        while i < d.count { p.writeValue(d.subdata(in: i..<min(i + step, d.count)), for: c, type: type); i += step }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: startAuto()
        case .poweredOff: state = .off
        default: state = .idle
        }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let ps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral], let p = ps.first {
            peripheral = p; p.delegate = self
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        guard let n = name, !n.isEmpty else { return }
        if UserDefaults.standard.string(forKey: kUUID) == nil && !found.contains(where: { $0.identifier == p.identifier }) { found.append(p) }
        // Gespeicherter Name oder erster passender Adapter → automatisch verbinden
        if matchesName(n) { log("Adapter gefunden: \(n)"); connect(p) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        log("Verbunden mit \(p.name ?? "Adapter"), suche Dienste")
        rx = nil; tx = nil
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("Verbindung fehlgeschlagen: \(error?.localizedDescription ?? "?")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if let p = self?.peripheral { self?.central.connect(p, options: nil) } }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        log("Adapter getrennt – verbinde automatisch neu")
        rx = nil; tx = nil
        onLost?()
        guard peripheral?.identifier == p.identifier else { return }
        state = .connecting
        central.connect(p, options: nil)   // iOS verbindet, sobald der Adapter wieder da ist
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        p.services?.forEach { p.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard rx == nil, let chars = s.characteristics else { return }
        var r: CBCharacteristic?, t: CBCharacteristic?
        if let cand = candidates.first(where: { $0.svc == s.uuid }) {
            r = chars.first { $0.uuid == cand.rx }
            t = chars.first { $0.uuid == cand.tx }
        } else {   // unbekannter Dienst: erste Notify- und erste Write-Eigenschaft
            r = chars.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
            t = chars.first { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
            if r == nil || t == nil { return }
        }
        guard let rr = r, let tt = t else { return }
        rx = rr; tx = tt
        log("Dienst \(s.uuid.uuidString) genutzt")
        p.setNotifyValue(true, for: rr)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == rx?.uuid, ch.isNotifying else { return }
        UserDefaults.standard.set(p.identifier.uuidString, forKey: kUUID)
        if let n = p.name, !n.isEmpty { UserDefaults.standard.set(n, forKey: kName); deviceName = n }
        state = .ready
        onReady?()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == rx?.uuid, let d = ch.value else { return }
        onData?(String(decoding: d, as: UTF8.self))   // tolerant: ein ungültiges Byte darf nicht die ganze Antwort (samt „>“) verwerfen
    }
}
