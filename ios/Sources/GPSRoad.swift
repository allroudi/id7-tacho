import CoreLocation
import Foundation
import UIKit

/// Straßentyp per GPS: OSM-Straßenkacheln (~2 km) werden einmal geladen und lokal abgeglichen.
/// Gesendet wird nur der Kachelrahmen (keine Position, keine Kennung). Standard: AUS.
enum OSMRoad {
    struct Way: Codable {
        var road: String?      // Road.rawValue oder nil = unklar
        var oneway: Bool
        var pts: [Double]      // lat, lon, lat, lon …
        var limit: Int? = nil  // Tempolimit in km/h, falls bekannt
    }

    /// Tempolimit aus den OSM-Angaben; ohne Schild gelten innerorts 50, außerorts (Landstraße) 100
    static func speedLimit(tags: [String: String]) -> Int? {
        if let v = speedValue(tags["maxspeed"]) { return tags["maxspeed"]?.contains("mph") == true ? nil : v }
        let t = (tags["maxspeed"] ?? tags["maxspeed:type"] ?? tags["source:maxspeed"] ?? tags["zone:traffic"] ?? "").lowercased()
        if t.hasSuffix(":urban") { return 50 }
        if t.hasSuffix(":rural") { return 100 }
        return nil
    }

    private static func speedValue(_ s: String?) -> Int? {
        guard let s = s else { return nil }
        let digits = s.prefix { $0.isNumber }
        return Int(digits)
    }

    static func classify(tags: [String: String]) -> Road? {
        guard let hw = tags["highway"] else { return nil }
        let ms = speedValue(tags["maxspeed"])
        func bySpeed() -> Road? {
            if let v = ms { return v <= 50 ? .stadt : v >= 60 ? .land : nil }
            let t = (tags["maxspeed:type"] ?? tags["source:maxspeed"] ?? tags["zone:traffic"] ?? tags["maxspeed"] ?? "").lowercased()
            if t.hasSuffix(":urban") { return .stadt }
            if t.hasSuffix(":rural") { return .land }
            return nil
        }
        switch hw {
        case "motorway", "motorway_link": return .bahn
        case "trunk", "trunk_link":
            if tags["maxspeed"] == nil || tags["maxspeed"] == "none" { return .bahn }
            if let v = ms, v >= 100 { return .bahn }
            return bySpeed()
        case "residential", "living_street": return .stadt
        case "primary", "primary_link", "secondary", "secondary_link", "tertiary", "tertiary_link", "unclassified": return bySpeed()
        default: return nil
        }
    }

    /// Abstand Punkt–Strecke in Metern (ebene Näherung) und Richtung der Strecke in Grad
    private static func segDist(px: Double, py: Double, ax: Double, ay: Double, bx: Double, by: Double) -> (d: Double, bearing: Double) {
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? ((px - ax) * dx + (py - ay) * dy) / len2 : 0
        t = max(0, min(1, t))
        let cx = ax + t * dx, cy = ay + t * dy
        var bearing = atan2(dx, dy) * 180 / .pi
        if bearing < 0 { bearing += 360 }
        return (hypot(px - cx, py - cy), bearing)
    }

    /// Passende Straßenklasse für eine Position. nil = kein eindeutiger Treffer.
    static func match(lat: Double, lon: Double, acc: Double, course: Double, speed: Double, ways: [Way]) -> (road: Road, limit: Int?)? {
        let kx = 111_320 * cos(lat * .pi / 180), ky = 110_540.0
        let limit = min(40, max(20, acc) + 15)
        var best: (d: Double, road: String?, limit: Int?)? = nil
        var second: (d: Double, road: String?, limit: Int?)? = nil
        for w in ways {
            var i = 0
            while i + 3 < w.pts.count {
                let ax = (w.pts[i + 1] - lon) * kx, ay = (w.pts[i] - lat) * ky
                let bx = (w.pts[i + 3] - lon) * kx, by = (w.pts[i + 2] - lat) * ky
                i += 2
                let r = segDist(px: 0, py: 0, ax: ax, ay: ay, bx: bx, by: by)
                if r.d > limit { continue }
                if course >= 0 && speed > 3 {
                    var diff = abs(r.bearing - course).truncatingRemainder(dividingBy: 360)
                    if diff > 180 { diff = 360 - diff }
                    if !w.oneway && diff > 90 { diff = 180 - diff }
                    if diff > 35 { continue }
                }
                let cand = (d: r.d, road: w.road, limit: w.limit)
                if best == nil || cand.d < best!.d { if let b = best, b.road != cand.road { second = b }; best = cand }
                else if cand.road != best!.road && (second == nil || cand.d < second!.d) { second = cand }
            }
        }
        guard let b = best, let road = b.road else { return nil }
        if let s = second, s.road != b.road, s.d - b.d < 5 { return nil }   // Brücke/Parallelstraße → unklar
        return Road(rawValue: road).map { (road: $0, limit: b.limit) }
    }
}

@MainActor
final class RoadLocator: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "id7gpsroad")
            if enabled, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
            if !enabled { stop() }
            updateStatus()
        }
    }
    @Published private(set) var stableRoad: Road?
    @Published private(set) var stableLimit: Int?
    private var pendingLimit: Int?, pendingLimitCount = 0
    @Published private(set) var status = "Aus"
    private(set) var gpsSpeedKmh: Double?

    private let manager = CLLocationManager()
    private var active = false
    private var tiles: [String: [OSMRoad.Way]] = [:]
    private var loading = Set<String>()
    private var lastRequest = Date.distantPast
    private var requestTimes: [Date] = []
    private var backoff = 0.0, backoffUntil = Date.distantPast
    private var pending: Road?, pendingCount = 0, pendingSince = Date()
    private var lastMatch = Date.distantPast
    private var lastSpeedFix = Date.distantPast
    private var lastResult = ""
    private let dLat = 0.02, dLon = 0.03          // ~2 km: auch bei Autobahntempo im Anfragelimit
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 15; c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()
    private lazy var cacheDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("roadtiles3")
        for old in ["roadtiles", "roadtiles2"] { try? FileManager.default.removeItem(at: u.deletingLastPathComponent().appendingPathComponent(old)) }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    override init() {
        enabled = (UserDefaults.standard.object(forKey: "id7gpsroad") as? Bool) ?? true   // auf Wunsch des Besitzers standardmäßig an; im Adapter-Tab abschaltbar
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 20
        manager.allowsBackgroundLocationUpdates = false
        trimCache()
        if enabled && manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        updateStatus()
    }

    // MARK: Steuerung

    /// Nur aktiv, wenn eingeschaltet, App im Vordergrund und Adapter verbunden
    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on { if authorized { manager.startUpdatingLocation() } } else { stop() }
        updateStatus()
    }

    private var authorized: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) }

    private func stop() {
        manager.stopUpdatingLocation()
        active = false; stableRoad = nil; stableLimit = nil; pending = nil; pendingCount = 0; gpsSpeedKmh = nil
    }

    /// Jede Sekunde: ohne Treffer seit 25 s zurück auf die Tempo-Erkennung; veraltete GPS-Geschwindigkeit verwerfen
    func housekeeping() {
        if stableRoad != nil && Date().timeIntervalSince(lastMatch) > 25 { stableRoad = nil; stableLimit = nil; pending = nil; pendingCount = 0 }
        if gpsSpeedKmh != nil && Date().timeIntervalSince(lastSpeedFix) > 3 { gpsSpeedKmh = nil }
    }

    func clearCache() {
        tiles = [:]
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        updateStatus()
    }

    private func updateStatus() {
        if !enabled { status = "Aus (nur Tempo)"; return }
        switch manager.authorizationStatus {
        case .denied, .restricted: status = "Standort verweigert – in den iOS-Einstellungen erlauben"; return
        case .notDetermined: status = "Warte auf Standort-Erlaubnis"; return
        default: break
        }
        let n = (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path).count) ?? 0
        status = (active ? "Aktiv" : "Bereit (läuft nur bei Verbindung im Vordergrund)") + " · \(n) Kacheln" + (lastResult.isEmpty ? "" : " · " + lastResult)
    }

    // MARK: Delegate

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated {
            if self.enabled && self.active && self.authorized { self.manager.startUpdatingLocation() }
            self.updateStatus()
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        MainActor.assumeIsolated { if let l = locs.last { self.handle(l) } }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    // MARK: Verarbeitung

    private func handle(_ l: CLLocation) {
        guard enabled, active, l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 50, abs(l.timestamp.timeIntervalSinceNow) < 5 else { return }
        if l.speedAccuracy >= 0 && l.speedAccuracy <= 2 && l.speed >= 0 { gpsSpeedKmh = l.speed * 3.6; lastSpeedFix = Date() }
        guard l.speed >= 15 / 3.6 else { lastMatch = Date(); return }  // nur bei Fahrt ab 15 km/h; im Stau/an der Ampel Ergebnis halten
        let lat = l.coordinate.latitude, lon = l.coordinate.longitude
        let tx = Int(floor(lon / dLon)), ty = Int(floor(lat / dLat))
        ensureTile(tx, ty)
        for k in tiles.keys where { let p = k.split(separator: "_").compactMap { Int($0) }; return p.count == 2 && (abs(p[0] - ty) > 2 || abs(p[1] - tx) > 2) }() { tiles[k] = nil }   // weit entfernte Kacheln aus dem Speicher
        // Nachbarkachel vorladen, wenn der Rand näher als 400 m liegt (in Fahrtrichtung)
        let fx = lon / dLon - Double(tx), fy = lat / dLat - Double(ty)
        let mx = 400 / (111_320 * cos(lat * .pi / 180) * dLon), my = 400 / (110_540 * dLat)
        if l.course >= 0 {
            let s = sin(l.course * .pi / 180), c = cos(l.course * .pi / 180)
            if s > 0.3 && fx > 1 - mx { ensureTile(tx + 1, ty) }
            if s < -0.3 && fx < mx { ensureTile(tx - 1, ty) }
            if c > 0.3 && fy > 1 - my { ensureTile(tx, ty + 1) }
            if c < -0.3 && fy < my { ensureTile(tx, ty - 1) }
        }
        var ways: [OSMRoad.Way] = []
        // eigene Kachel und nur Nachbarn, deren Rand näher als 100 m liegt
        let nx = mx / 4, ny = my / 4
        let xs: [Int] = [0] + (fx < nx ? [-1] : []) + (fx > 1 - nx ? [1] : [])
        let ys: [Int] = [0] + (fy < ny ? [-1] : []) + (fy > 1 - ny ? [1] : [])
        for dx in xs { for dy in ys { if let w = tiles[key(tx + dx, ty + dy)] { ways += w } } }
        guard let m = OSMRoad.match(lat: lat, lon: lon, acc: l.horizontalAccuracy, course: l.course, speed: l.speed, ways: ways) else { return }
        let r = m.road
        lastMatch = Date()
        if r == stableRoad {
            pending = nil; pendingCount = 0
            // Neues Limit erst nach 3 gleichen Treffern übernehmen (Kreuzungen, Brücken)
            if m.limit == pendingLimit { pendingLimitCount += 1 } else { pendingLimit = m.limit; pendingLimitCount = 1 }
            if pendingLimitCount >= 3 && stableLimit != m.limit { stableLimit = m.limit }
            return
        }
        if r == pending { pendingCount += 1 } else { pending = r; pendingCount = 1; pendingSince = Date() }
        if pendingCount >= 4 && Date().timeIntervalSince(pendingSince) >= 6 { stableRoad = r; stableLimit = m.limit; pendingLimit = m.limit; pendingLimitCount = 0; pending = nil; pendingCount = 0 }
    }

    private func key(_ tx: Int, _ ty: Int) -> String { "\(ty)_\(tx)" }

    private func ensureTile(_ tx: Int, _ ty: Int) {
        let k = key(tx, ty)
        if tiles[k] != nil || loading.contains(k) { return }
        let file = cacheDir.appendingPathComponent(k + ".json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path), let mod = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mod) < 90 * 86400, let d = try? Data(contentsOf: file), let w = try? JSONDecoder().decode([OSMRoad.Way].self, from: d) {
            tiles[k] = w; return
        }
        fetch(tx, ty, k, file)
    }

    private func fetch(_ tx: Int, _ ty: Int, _ k: String, _ file: URL) {
        let now = Date()
        requestTimes = requestTimes.filter { now.timeIntervalSince($0) < 3600 }
        guard loading.isEmpty, now >= backoffUntil, now.timeIntervalSince(lastRequest) >= 5, requestTimes.count < 120 else { return }
        loading.insert(k); lastRequest = now; requestTimes.append(now)
        let s = Double(ty) * dLat, w = Double(tx) * dLon, n = s + dLat, e = w + dLon
        let q = "[out:json][timeout:10];way[\"highway\"~\"^(motorway|motorway_link|trunk|trunk_link|primary|primary_link|secondary|secondary_link|tertiary|tertiary_link|unclassified|residential|living_street)$\"](\(s),\(w),\(n),\(e));out body geom qt;"
        var req = URLRequest(url: URL(string: "https://overpass-api.de/api/interpreter")!)
        req.httpMethod = "POST"
        req.setValue("ID7Tacho/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var cs = CharacterSet.alphanumerics; cs.insert(charactersIn: "-._~")
        req.httpBody = ("data=" + (q.addingPercentEncoding(withAllowedCharacters: cs) ?? "")).data(using: .utf8)
        Task { [weak self] in
            guard let self else { return }
            do {
                let (data, resp) = try await self.session.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let ways = await Task.detached { Self.parseWays(data) }.value
                guard let ways else { throw URLError(.cannotParseResponse) }
                self.tiles[k] = ways
                if let d = try? JSONEncoder().encode(ways) { try? d.write(to: file) }
                self.backoff = 0; self.lastResult = "letzte Abfrage ok"
            } catch {
                self.backoff = min(300, max(30, self.backoff * 2)); self.backoffUntil = Date().addingTimeInterval(self.backoff)
                self.lastResult = "Abfrage fehlgeschlagen"
            }
            self.loading.remove(k)
            self.updateStatus()
        }
    }

    nonisolated private static func parseWays(_ data: Data) -> [OSMRoad.Way]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let els = obj["elements"] as? [[String: Any]] else { return nil }
        var out: [OSMRoad.Way] = []
        for e in els {
            guard e["type"] as? String == "way", let g = e["geometry"] as? [[String: Double]], g.count >= 2 else { continue }
            let tags = (e["tags"] as? [String: String]) ?? [:]
            var pts: [Double] = []
            for p in g { if let la = p["lat"], let lo = p["lon"] { pts += [la, lo] } }
            out.append(OSMRoad.Way(road: OSMRoad.classify(tags: tags)?.rawValue, oneway: tags["oneway"] == "yes" || tags["highway"] == "motorway", pts: pts, limit: OSMRoad.speedLimit(tags: tags)))
        }
        return out
    }

    private func trimCache() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentModificationDateKey]), files.count > 300 else { return }
        let sorted = files.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for f in sorted.prefix(files.count - 300) { try? fm.removeItem(at: f) }
    }
}
