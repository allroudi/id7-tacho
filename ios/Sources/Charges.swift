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

    static let dcThreshold = 16.0
    var isDC: Bool { peakKW >= Self.dcThreshold }
    var typeName: String { isDC ? "DC" : "AC" }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    var avgKW: Double? { duration > 60 ? kWh / (duration / 3600) : nil }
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
    func add(_ c: ChargeRecord) {
        charges.insert(c, at: 0)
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
        var s = "Start;Ende;Art;kWh;Ladestand Start;Ladestand Ende;Spitze kW;Ø kW;Dauer min;Akkutemp. Start;Akkutemp. max\n"
        func n(_ v: Double?, _ d: Int = 1) -> String { v.map { String(format: "%.\(d)f", $0).replacingOccurrences(of: ".", with: ",") } ?? "" }
        for c in charges.reversed() {
            s += [f.string(from: c.start), f.string(from: c.end), c.typeName, n(c.kWh, 2), n(c.socStart), n(c.socEnd), n(c.peakKW), n(c.avgKW),
                  n(c.duration / 60, 0), n(c.tempStart), n(c.tempMax)].joined(separator: ";") + "\n"
        }
        return s
    }
}

// MARK: - Auswertung

struct ChargeStats {
    struct Part { var n = 0; var kWh = 0.0; var seconds = 0.0; var peak = 0.0
        var avgKW: Double? { seconds > 60 ? kWh / (seconds / 3600) : nil } }
    var ac = Part(), dc = Part()
    var total: Double { ac.kWh + dc.kWh }
    var dcShare: Double? { total > 0.1 ? dc.kWh / total : nil }
    var biggest: ChargeRecord?, fastest: ChargeRecord?, longest: ChargeRecord?
    init(_ cs: [ChargeRecord]) {
        for c in cs {
            if c.isDC { dc.n += 1; dc.kWh += c.kWh; dc.seconds += c.duration; dc.peak = max(dc.peak, c.peakKW) }
            else { ac.n += 1; ac.kWh += c.kWh; ac.seconds += c.duration; ac.peak = max(ac.peak, c.peakKW) }
        }
        biggest = cs.max { $0.kWh < $1.kWh }
        fastest = cs.max { $0.peakKW < $1.peakKW }
        longest = cs.max { $0.duration < $1.duration }
    }
}

// MARK: - Erfassung (läuft in OBDSession.tick)

extension OBDSession {
    /// Erfasst Ladevorgänge: Start bei Laden (Tempo < 1, Leistung ≤ −1,5 kW), Ende nach 2 min ohne Laden oder 5 min ohne Adapter.
    func chargeTick() {
        let now = Date(); let dt = max(0, min(3, now.timeIntervalSince(lastChargeTick))); lastChargeTick = now
        if let c = curCharge, now.timeIntervalSince(c.end) > 600 { finishCharge(); return }   // liegen gebliebener Vorgang (App war beendet)
        if link.state != .ready {
            if curCharge != nil {
                if chargeOfflineSince == nil { chargeOfflineSince = now }
                if now.timeIntervalSince(chargeOfflineSince!) > 300 { finishCharge() }
            }
            return
        }
        chargeOfflineSince = nil
        if charging, let p = power {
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
            if tickCount % 10 == 0 { saveCharge() }
        } else if let c = curCharge, now.timeIntervalSince(c.end) > 120 {
            finishCharge()
        }
    }
    func finishCharge() {
        if let c = curCharge, c.kWh >= 0.3, c.duration >= 120 { charges.add(c); sendChargeToHA(c) }
        curCharge = nil
        UserDefaults.standard.removeObject(forKey: "id7curCharge")
    }
    func saveCharge() {
        if let c = curCharge, let d = try? JSONEncoder().encode(c) { UserDefaults.standard.set(d, forKey: "id7curCharge") }
    }
    static func loadCurCharge() -> ChargeRecord? {
        guard let d = UserDefaults.standard.data(forKey: "id7curCharge") else { return nil }
        return try? JSONDecoder().decode(ChargeRecord.self, from: d)
    }
    func sendChargeToHA(_ c: ChargeRecord) {
        guard haURL != nil else { return }
        var d: [String: Any] = ["type": "charge", "charge": c.typeName, "start": ISO8601DateFormatter().string(from: c.start),
                                "kWh": (c.kWh * 100).rounded() / 100, "peakKw": r1(c.peakKW), "minutes": Int((c.duration / 60).rounded())]
        if let a = c.avgKW { d["avgKw"] = r1(a) }
        if let s = c.socStart { d["socStart"] = r1(s) }
        if let s = c.socEnd { d["socEnd"] = r1(s) }
        queueForHA(d)
    }
}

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
                    Section { Text("Noch kein Ladevorgang aufgezeichnet. Die App erfasst jedes Laden, solange sie mit dem Adapter verbunden ist (Laden = Auto steht, Leistung negativ). AC oder DC wird aus der Spitzenleistung erkannt: bis 11 kW AC, darüber DC.").font(.footnote).foregroundStyle(.secondary) }
                } else if !inRange.isEmpty {
                    kpiSection(st)
                    if shown.count >= 2 { chartSection(shown) }
                    recordsSection(st)
                    listSection(shown)
                    Section {
                        ShareLink("Als CSV exportieren", item: store.csv)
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
                        Text("\(Self.dayFmt.string(from: c.start)) · \(c.typeName)").font(.subheadline)
                        Spacer()
                        Text("\(fmt(c.kWh, 1)) kWh").font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }
            } else {
                Text("Balken antippen für Details").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func recordsSection(_ st: ChargeStats) -> some View {
        Section("Rekorde") {
            if let c = st.biggest { rec("battery.100.bolt", "Größte Ladung", c, "\(fmt(c.kWh, 1)) kWh") }
            if let c = st.fastest { rec("bolt.fill", "Höchste Leistung", c, "\(fmt(c.peakKW, 0)) kW") }
            if let c = st.longest { rec("clock", "Längste Ladung", c, dur(c.duration)) }
        }
    }
    private func rec(_ icon: String, _ title: String, _ c: ChargeRecord, _ value: String) -> some View {
        NavigationLink(value: c.id) {
            HStack {
                Image(systemName: icon).foregroundStyle(kindColor(c.isDC)).frame(width: 28)
                VStack(alignment: .leading) { Text(title).font(.subheadline.weight(.semibold)); Text("\(Self.dayFmt.string(from: c.start)) · \(c.typeName)").font(.caption).foregroundStyle(.secondary) }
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
                            Text(c.typeName).font(.caption.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 1)
                                .background(kindColor(c.isDC).opacity(0.25), in: Capsule()).foregroundStyle(kindColor(c.isDC))
                            Spacer()
                            Text("\(fmt(c.kWh, 1)) kWh").font(.subheadline.monospacedDigit()).foregroundStyle(kindColor(c.isDC))
                        }
                        Text("\(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) % · \(dur(c.duration)) · max \(fmt(c.peakKW, 0)) kW\(c.avgKW.map { " · Ø \(fmt($0, 1)) kW" } ?? "")")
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
    var body: some View {
        if let c = obd.curCharge {
            Section("Lädt gerade") {
                HStack {
                    Image(systemName: c.isDC ? "bolt.fill" : "powerplug.fill").foregroundStyle(c.isDC ? Color.chargeDC : Color.chargeAC).font(.title2)
                    VStack(alignment: .leading) {
                        Text("\(c.typeName) · \(fmt(c.kWh, 1)) kWh").font(.title3.weight(.semibold).monospacedDigit())
                        Text("\(dur(c.duration)) · Spitze \(fmt(c.peakKW, 1)) kW\(c.peakKW < ChargeRecord.dcThreshold ? " (Art vorläufig)" : "")").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) %").font(.headline.monospacedDigit())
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
                        Text("\(fmt(c.kWh, 1)) kWh").font(.system(size: 40, weight: .bold, design: .rounded)).foregroundStyle(col)
                        Text(c.typeName).font(.headline).padding(.horizontal, 8).padding(.vertical, 2).background(col.opacity(0.25), in: Capsule()).foregroundStyle(col)
                    }
                }
                HStack {
                    tile("\(fmt(c.socStart, 0)) → \(fmt(c.socEnd, 0)) %", "Ladestand")
                    tile("\(Int(c.duration / 60)) min", "Dauer")
                }
                HStack {
                    tile("\(fmt(c.peakKW, 1)) kW", "Spitze")
                    tile(c.avgKW.map { "\(fmt($0, 1)) kW" } ?? "–", "Ø Leistung")
                }
                if c.tempStart != nil || c.tempMax != nil {
                    HStack {
                        tile(c.tempStart.map { "\(fmt($0, 0)) °C" } ?? "–", "Akku Start")
                        tile(c.tempMax.map { "\(fmt($0, 0)) °C" } ?? "–", "Akku max.")
                    }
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
