import SwiftUI

/// Nachtmodus: „Auto“ folgt der vom System automatisch geregelten Displayhelligkeit (dunkle Umgebung → gedämpfte Darstellung).
final class NightMode: ObservableObject {
    @Published var autoNight = false
    private var obs: NSObjectProtocol?
    init() {
        refresh()
        obs = NotificationCenter.default.addObserver(forName: UIScreen.brightnessDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }
    func refresh() { autoNight = UIScreen.main.brightness < 0.35 }
}

struct ContentView: View {
    let obd: OBDSession                  // ohne Beobachtung: sonst würde bei jedem Messwert die ganze TabView neu berechnet
    init(obd: OBDSession) { self.obd = obd }
    @StateObject private var night = NightMode()
    @AppStorage("id7night") private var nightSetting = 0      // 0 Auto, 1 Aus, 2 An
    #if DEBUG
    @State private var tab: Int = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-tab"), i + 1 < a.count, let n = Int(a[i + 1]) { return n }
        return 0
    }()
    #else
    @State private var tab = 0
    #endif
    @State private var batSeg = 0
    private func updateVisible() { obd.cellsVisible = (tab == 1 && batSeg == 0); obd.tempVisible = (tab == 1 && batSeg == 1) }
    private var dim: Bool { nightSetting == 2 || (nightSetting == 0 && night.autoNight) }

    var body: some View {
        TabView(selection: $tab) {
            DashboardView(tab: $tab, batSeg: $batSeg).tabItem { Label("Anzeige", systemImage: "gauge.with.dots.needle.67percent") }.tag(0)
            BatteryView(seg: $batSeg).tabItem { Label("Batterie", systemImage: "battery.100") }.tag(1)
            DriveLogView(obd: obd).tabItem { Label("Fahrten", systemImage: "road.lanes") }.tag(5)
            DTCView().tabItem { Label("Fehler", systemImage: "exclamationmark.triangle") }.tag(3)
            ConnectionView(obd: obd).tabItem { Label("Adapter", systemImage: "antenna.radiowaves.left.and.right") }.tag(2)
        }
        .onChange(of: tab) { _, _ in updateVisible() }
        .onChange(of: batSeg) { _, _ in updateVisible() }
        .modifier(LowSocAlert())
        .opacity(dim ? 0.68 : 1)
        .background(Color.black.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.4), value: dim)
    }
}

private struct LowSocAlert: ViewModifier {
    @EnvironmentObject var obd: OBDSession
    func body(content: Content) -> some View {
        content.alert("Ladestand niedrig", isPresented: $obd.askChargeApp) {
            Button("Lade-App öffnen") { obd.openChargeApp() }
            Button("Nicht jetzt", role: .cancel) {}
        } message: { Text("Spitzenlader öffnen und Ladestationen anzeigen?") }
    }
}

// MARK: Anzeige – Beschriftungen nach der VW-ID.-Software (an einer Stelle, damit sie leicht angepasst werden können)

enum VW {
    static let soc = "Ladestand"
    static let range = "Reichweite"
    static let battery = "Hochvoltbatterie"
    static let batteryShort = "Batterie"
    static let energy = "Energieinhalt"
    static let temp = "Batterietemperatur"
    static let power = "Leistung"
    static let regen = "Rekuperation"
    static let charging = "Ladeleistung"
    static let chargingIdle = "Ladevorgang aktiv"
    static let maxCharge = "Schnellladefähigkeit ≈"
    static let consumption = "Verbrauch"
    static let efficiency = "Effizienz"
    static let ecoSpeed = "Eco-Tempo"
    static let slower = "Tempo reduzieren"
    static let ideal = "Effizient"
    static let standstill = "Stillstand"
    static let ecoFrom = "Eco ab 20 km/h"
    static let manual = "MANUELL"
    static let auto = "AUTO"
}

/// Zahl mit deutschem Dezimalkomma; nil → „–“
func fmt(_ v: Double?, _ d: Int = 0) -> String {
    guard let v = v, v.isFinite else { return "–" }
    return String(format: "%.\(d)f", v).replacingOccurrences(of: ".", with: ",")
}

extension View {
    func card(_ border: Color = .clear) -> some View {
        self.padding(12)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(border, lineWidth: 2))
    }
}

struct CardLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Color.white.opacity(0.65)).lineLimit(1).minimumScaleFactor(0.7)
    }
}

struct BigValue: View {
    let text: String
    var color: Color = .white
    var size: CGFloat = 50
    private var empty: Bool { text.hasPrefix("–") }     // auch „– %“ und „– km“
    var body: some View {
        Text(text).font(.system(size: empty ? size * 0.55 : size, weight: .bold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(empty ? Color.white.opacity(0.3) : color)
    }
}

private func bandColor(_ eff: Int?) -> Color {
    guard let e = eff else { return Color.white }
    return e >= 92 ? Color.green : e >= 80 ? Color.yellow : Color.red
}
private func bandIcon(_ eff: Int?) -> String {
    guard let e = eff else { return "circle" }
    return e >= 92 ? "checkmark.circle.fill" : e >= 80 ? "exclamationmark.circle.fill" : "xmark.circle.fill"
}

// MARK: Geschwindigkeit

struct SpeedView: View {
    let speed: Double?
    var body: some View {
        GeometryReader { g in
            let fs = min(g.size.height * 0.92, g.size.width / 1.95) * (speed == nil ? 0.35 : 1)
            ZStack(alignment: .bottomTrailing) {
                Text(speed.map { String(Int($0)) } ?? "–")
                    .font(.system(size: fs, weight: .heavy, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .foregroundStyle(speed == nil ? Color.white.opacity(0.25) : Color.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("km/h").font(.title3.weight(.semibold)).foregroundStyle(Color.secondary)
            }
        }
    }
}

// MARK: Leistung / Rekuperation / Laden

struct PowerBar: View {
    let p: Double?
    var body: some View {
        GeometryReader { g in
            let half = g.size.width / 2
            let v = p ?? 0
            let left = CGFloat(min(1, max(0, -v) / 80)) * half
            let right = CGFloat(min(1, max(0, v) / 150)) * half
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Color.green).frame(width: left).offset(x: half - left)
                Capsule().fill(v > 60 ? Color.orange : Color.white).frame(width: right).offset(x: half)
                Rectangle().fill(Color.white.opacity(0.6)).frame(width: 2).offset(x: half - 1)
            }
        }
        .frame(height: 10)
        .animation(.easeOut(duration: 0.5), value: p)
    }
}

struct PowerCard: View {
    @EnvironmentObject var obd: OBDSession
    var body: some View {
        let p = obd.power
        let regen = (p ?? 0) < -0.5
        let title = obd.charging ? VW.charging : regen ? VW.regen : VW.power
        let shown = (regen || obd.charging) ? p.map { -$0 } : p
        let digits = (shown.map { abs($0) >= 100 } ?? false) ? 0 : 1
        VStack(spacing: 4) {
            CardLabel(title)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                BigValue(text: fmt(shown, digits), color: (regen || obd.charging) ? Color.green : Color.white, size: 52)
                Text("kW").font(.subheadline).foregroundStyle(Color.secondary)
            }
            if let tq = obd.torque {
                VStack(spacing: 0) {
                    Text("\(tq.estimated ? "≈ " : "")\(fmt(tq.nm, 0)) Nm").font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(tq.nm < 0 ? Color.green : Color.white)
                    if let n = obd.motorRpm { Text("\(fmt(abs(n), 0)) U/min").font(.caption.monospacedDigit()).foregroundStyle(Color.secondary) }
                }.lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Text("– Nm").font(.title3.weight(.bold)).foregroundStyle(Color.white.opacity(0.3))
            }
            Spacer(minLength: 0)
            PowerBar(p: p)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
    }
}

// MARK: Hochvoltbatterie

struct AkkuCard: View {
    @State private var askCarValue = false
    @State private var carValue = ""
    @EnvironmentObject var obd: OBDSession
    var compact = false
    private var col: Color { guard let s = obd.soc else { return Color.white }; return s < 15 ? Color.red : s < 30 ? Color.orange : Color.green }

    var body: some View {
        VStack(spacing: 6) {
            if !compact { HStack(spacing: 6) { Image(systemName: socIcon).foregroundStyle(col); ViewThatFits(in: .horizontal) { CardLabel(VW.battery); CardLabel(VW.batteryShort) } } }
            HStack(alignment: .top) {
                VStack(spacing: 0) {
                    CardLabel(VW.soc)
                    BigValue(text: fmt(obd.soc) + " %", color: col, size: compact ? 32 : 40)
                }.frame(maxWidth: .infinity)
                VStack(spacing: 0) { CardLabel(VW.range); BigValue(text: fmt(obd.rangeKm) + " km", size: compact ? 32 : 40) }.frame(maxWidth: .infinity)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(col).frame(width: g.size.width * CGFloat(min(1, max(0, (obd.soc ?? 0) / 100))))
                }
            }
            .frame(height: 8)
            Spacer(minLength: 0)
            if compact {
                VStack(spacing: 3) {
                    ViewThatFits(in: .horizontal) {
                        Text(base).lineLimit(1)
                        Text(shortLine).lineLimit(1)
                    }
                    .font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Color.white.opacity(0.85))
                    if !obd.charging { fastLine }
                }
            } else {
                VStack(spacing: 8) {
                    row(VW.energy, fmt(obd.energyKWh, 1) + " kWh")
                    row(VW.temp, fmt(obd.batTemp, 1) + " °C")
                    if !obd.charging { row(VW.maxCharge + " ✎", (obd.fastChargeEstimate.map(String.init) ?? "–") + " kW", Color.cyan) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
        .contentShape(Rectangle())
        .onTapGesture { if !obd.charging, obd.fastChargeEstimate != nil { carValue = ""; askCarValue = true } }
        .alert("Wert vom Auto eintragen", isPresented: $askCarValue) {
            TextField("kW", text: $carValue).keyboardType(.numberPad)
            Button("Übernehmen") { if let k = Double(carValue) { obd.addCarChargeValue(k) } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die App schätzt \(obd.fastChargeEstimate.map(String.init) ?? "–") kW. Was zeigt das Auto? Bitte im Stand ablesen und sofort eintragen.")
        }
    }

    private var fastLine: some View {
        let fc = obd.fastChargeEstimate.map(String.init) ?? "–"
        return ViewThatFits(in: .horizontal) {
            Text("\(VW.maxCharge) \(fc) kW ✎").lineLimit(1)
            Text("Laden ≈ \(fc) kW").lineLimit(1)
        }
        .font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(Color.cyan)
    }
    private func row(_ label: String, _ value: String, _ c: Color = .white) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.footnote).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Text(value).font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(c).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
    private var socIcon: String {
        guard let v = obd.soc else { return "battery.0" }
        return v < 15 ? "exclamationmark.triangle.fill" : v < 40 ? "battery.25" : v < 75 ? "battery.50" : "battery.100"
    }
    private var base: String { fmt(obd.energyKWh, 1) + " kWh · " + fmt(obd.batTemp, 1) + " °C" }
    private var shortLine: String { fmt(obd.energyKWh, 1) + " kWh · " + fmt(obd.batTemp, 0) + "°" }
}

// MARK: Effizienz / Eco-Tempo

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath()
        return p
    }
}

/// Skala wie bei einem Tuner: Streifen = Bereiche der Effizienz, Strich = Eco-Tempo, Pfeil = aktuelles Tempo
struct EcoScale: View {
    let window: ClosedRange<Double>
    let green: ClosedRange<Int>
    let yellow: ClosedRange<Int>
    let vopt: Int
    let speed: Double?

    private func px(_ v: Double, _ w: CGFloat) -> CGFloat {
        w * CGFloat(min(1, max(0, (v - window.lowerBound) / (window.upperBound - window.lowerBound))))
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let y: CGFloat = 14, h: CGFloat = 10
                    func band(_ a: Double, _ b: Double, _ c: Color) {
                        let x0 = px(a, size.width), x1 = px(b, size.width)
                        ctx.fill(Path(roundedRect: CGRect(x: x0, y: y, width: max(3, x1 - x0), height: h), cornerRadius: 5), with: .color(c))
                    }
                    band(window.lowerBound, window.upperBound, Color.red.opacity(0.55))
                    band(Double(yellow.lowerBound), Double(yellow.upperBound), Color.yellow)
                    band(Double(green.lowerBound), Double(green.upperBound), Color.green)
                    var t = (window.lowerBound / 10).rounded(.up) * 10
                    while t <= window.upperBound {
                        let x = px(t, size.width)
                        ctx.fill(Path(CGRect(x: x - 0.5, y: y + h + 1, width: 1, height: 4)), with: .color(Color.white.opacity(0.4)))
                        if Int(t) % 20 == 0 {
                            let anchor: UnitPoint = x < 10 ? .leading : (x > size.width - 10 ? .trailing : .center)
                            ctx.draw(Text(String(Int(t))).font(.system(size: 11)).foregroundColor(Color.white.opacity(0.6)), at: CGPoint(x: x, y: y + h + 13), anchor: anchor)
                        }
                        t += 10
                    }
                    ctx.fill(Path(CGRect(x: px(Double(vopt), size.width) - 1, y: y - 5, width: 2, height: h + 10)), with: .color(Color.white))
                }
                if let v = speed {
                    let x = px(v, w)
                    Triangle().fill(Color.white).frame(width: 14, height: 10).offset(x: x - 7, y: 0)
                    Capsule().fill(Color.white).frame(width: 4, height: 28).offset(x: x - 2, y: 6)
                }
            }
            .animation(.easeInOut(duration: 0.9), value: speed)
        }
        .frame(height: 40)
    }
}

struct HintLabel: View {
    let symbol: String, big: String, word: String
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 32, weight: .bold)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                BigValue(text: big, color: color, size: 44)
                Text(word).font(.headline).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
    }
}

struct EcoCard: View {
    @State private var confirmEnd = false
    @EnvironmentObject var obd: OBDSession
    let compact: Bool

    var body: some View {
        let st = obd.ecoState
        let road = obd.road.current
        let idle = st.hint == .idle
        let col = bandColor(st.eff)
        VStack(spacing: 6) {
            header(st, road)
            main(st, idle: idle, col: col)
                .frame(maxHeight: .infinity)
            EcoScale(window: road.window, green: st.green, yellow: st.yellow, vopt: st.vopt, speed: idle ? nil : obd.speed)
                .opacity(idle ? 0.5 : 1)
            footer(st)
        }
        .card(idle ? Color.clear : col)
        .contentShape(Rectangle())
        .onTapGesture { obd.cycleRoad() }                    // automatisch → Stadt → Landstraße → Autobahn
        .sensoryFeedback(.selection, trigger: obd.road.manual)
        .animation(.easeInOut(duration: 0.3), value: st.eff.map { $0 >= 92 ? 0 : $0 >= 80 ? 1 : 2 })
    }

    private var badgeText: String { obd.road.manual != nil ? VW.manual : obd.road.viaGPS ? "GPS" : VW.auto }

    private func header(_ st: EcoState, _ road: Road) -> some View {
        HStack {
            HStack(spacing: 5) {
                Image(systemName: road.icon)
                Text(road.short).lineLimit(1).minimumScaleFactor(0.7)
                if let l = obd.road.limit {                          // Tempolimit laut Karte, wie ein Verkehrsschild
                    Text("\(l)").font(.system(size: 11, weight: .heavy)).foregroundStyle(.black).frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white)).overlay(Circle().stroke(Color.red, lineWidth: 3))
                        .accessibilityLabel("Tempolimit \(l)")
                }
                Text(badgeText).font(.caption2.bold()).padding(.horizontal, 5).background(Capsule().fill(Color.white.opacity(0.15)))
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.white.opacity(0.12)))
            Spacer(minLength: 4)
            if let e = st.eff {
                HStack(spacing: 4) {
                    Image(systemName: bandIcon(e))
                    Text(VW.efficiency).font(.caption.weight(.semibold)).lineLimit(1)
                    Text("\(e) %").font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                }
                .foregroundStyle(bandColor(e))
            }
        }
    }

    @ViewBuilder
    private func main(_ st: EcoState, idle: Bool, col: Color) -> some View {
        HStack {
            if idle {
                VStack(alignment: .leading, spacing: 2) {
                    Text(idleReason).font(.title3.weight(.semibold)).foregroundStyle(Color.white.opacity(0.55)).lineLimit(1).minimumScaleFactor(0.6)
                }
            } else {
                switch st.hint {
                case .slower(let d): HintLabel(symbol: "arrow.down", big: "−\(d)", word: VW.slower, color: col)
                default: HintLabel(symbol: "checkmark", big: VW.ideal, word: "", color: col)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 0) {
                CardLabel(VW.ecoSpeed)
                BigValue(text: "\(st.vopt)", color: idle ? Color.white.opacity(0.55) : Color.white, size: 40)
                Text("km/h").font(.caption).foregroundStyle(Color.secondary)
            }
        }
    }

    private var idleReason: String {
        if obd.charging { return VW.chargingIdle }
        if let s = obd.speed, s < 1 { return VW.standstill }
        return VW.ecoFrom
    }

    private func footer(_ st: EcoState) -> some View {
        let now: Double? = obd.consNow.map { max(-99, min(99, $0)) }
        let regen = (now ?? 0) < 0
        let nowS = now == nil ? "–" : regen ? "Rekup." : fmt(now, 1)
        let avgS = fmt(obd.tripAvg, 1)
        let extra = obd.ecoExtraKm(st).map { " · +\($0) km" } ?? ""
        func col(_ cap: String, _ v: String, _ c: Color = .white) -> some View {
            VStack(spacing: 0) {
                Text(cap).font(.caption2.weight(.semibold)).foregroundStyle(Color.white.opacity(0.55))
                Text(v).font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(c)
            }.frame(maxWidth: .infinity)
        }
        return ViewThatFits(in: .horizontal) {
            if !compact {
                VStack(spacing: 2) {
                    HStack(spacing: 0) { col(VW.consumption, nowS); col("Ø Fahrt", avgS); col("Eco", fmt(st.costOpt, 1), .green) }
                    Text("kWh/100 km · Nebenverbraucher \(fmt(st.aux, 1)) kW" + extra).font(.caption2).foregroundStyle(Color.white.opacity(0.55)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Text("Jetzt \(nowS) · Ø \(avgS) · Eco \(fmt(st.costOpt, 1))").font(.callout.weight(.semibold).monospacedDigit()).lineLimit(1)
        }
        .foregroundStyle(Color.white.opacity(0.9))
        .contentShape(Rectangle())
        .onLongPressGesture { if obd.tripKm >= 0.1 { confirmEnd = true } }
        .confirmationDialog(obd.tripKm >= 0.5 ? "Fahrt beenden und speichern?" : "Fahrt beenden? Unter 0,5 km wird sie nicht gespeichert.", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("Fahrt beenden") { UINotificationFeedbackGenerator().notificationOccurred(.success); obd.resetTrip() }
        }
    }
}

// MARK: Seite „Anzeige“

struct DashboardView: View {
    @EnvironmentObject var obd: OBDSession
    @Binding var tab: Int
    @Binding var batSeg: Int
    @AppStorage("id7focus") private var focus = false
    @Environment(\.verticalSizeClass) private var vsc
    private var landscape: Bool { vsc == .compact }

    private var statusDot: Color { obd.status.contains("✓") ? Color.green : Color.orange }

    @ViewBuilder private var lowBadge: some View {
        if let l = obd.lowSocLevel {
            Label("Ladestand niedrig", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold)).foregroundStyle(.black).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(l <= 10 ? Color.red : Color.orange))
        }
    }

    @ViewBuilder private var outsideChip: some View {
        if let t = obd.outsideTemp {
            Label(fmt(t, 0) + " °C", systemImage: "thermometer.medium")
                .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Color.secondary).lineLimit(1).fixedSize()
        }
    }

    /// Nur im Schlafmodus: sofort wieder abfragen
    @ViewBuilder private var wakeButton: some View {
        if obd.sleeping { Button("Wecken") { obd.wake() }.font(.caption.weight(.semibold)).buttonStyle(.bordered).controlSize(.mini).fixedSize() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle().fill(statusDot).frame(width: 8, height: 8)
            Text(obd.status).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
            lowBadge
            Spacer()
            wakeButton
            outsideChip
            Button { focus.toggle() } label: { Image(systemName: focus ? "square.grid.2x2" : "scope").font(.title3).frame(minWidth: 40, minHeight: 32).contentShape(Rectangle()) }
                .accessibilityLabel(focus ? "Alle Kacheln" : "Fokus-Modus")
        }
    }

    /// Im Querformat blendet die App die untere Leiste aus; die Seiten wechselt man über das Menü oben links.
    private var menu: some View {
        Menu {
            Button(focus ? "Alle Kacheln" : "Fokus-Modus") { focus.toggle() }
            Button("Zellen") { batSeg = 0; tab = 1 }
            Button("Temperaturen") { batSeg = 1; tab = 1 }
            Button("Fahrten") { tab = 5 }
            Button("Fehler") { tab = 3 }
            Button("Adapter") { tab = 2 }
        } label: { Image(systemName: "ellipsis.circle").font(.title2) }
    }

    var body: some View {
        // Takt, damit Werte nach Ablauf ihrer Frische wieder „–“ zeigen
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            GeometryReader { g in
                if landscape { landscapeLayout(g.size) } else { portraitLayout(g.size) }
            }
        }
        .toolbar(landscape ? .hidden : .visible, for: .tabBar)
    }

    private func portraitLayout(_ s: CGSize) -> some View {
        if focus { return AnyView(portraitFocus(s)) }
        return AnyView(portraitNormal(s))
    }

    private func portraitFocus(_ s: CGSize) -> some View {
        VStack(spacing: 10) {
            header
            SpeedView(speed: obd.speed).frame(height: s.height * 0.40)
            EcoCard(compact: false).frame(height: s.height * 0.32)
            HStack(spacing: 0) {
                VStack(spacing: 0) { CardLabel(VW.soc); BigValue(text: fmt(obd.soc) + " %", color: .green, size: 48) }.frame(maxWidth: .infinity)
                VStack(spacing: 0) { CardLabel(VW.range); BigValue(text: fmt(obd.rangeKm) + " km", size: 48) }.frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity).card()
        }
        .padding(.horizontal, 16).padding(.top, 4)
    }

    private func portraitNormal(_ s: CGSize) -> some View {
        VStack(spacing: 10) {
            header
            SpeedView(speed: obd.speed).frame(height: s.height * 0.30)
            EcoCard(compact: false).frame(height: s.height * 0.30)
            HStack(spacing: 10) {
                PowerCard().frame(width: (s.width - 32 - 10) * 0.42)
                AkkuCard()
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 16).padding(.top, 4)
    }

    private func focusLayout(_ s: CGSize) -> some View {
        HStack(spacing: 10) {
            SpeedView(speed: obd.speed).frame(width: s.width * 0.56)
            VStack(spacing: 10) {
                EcoCard(compact: s.height < 400).frame(height: s.height * 0.58)
                HStack(spacing: 0) {
                    VStack(spacing: 0) { CardLabel(VW.soc); BigValue(text: fmt(obd.soc) + " %", color: .green, size: 44) }.frame(maxWidth: .infinity)
                    VStack(spacing: 0) { CardLabel(VW.range); BigValue(text: fmt(obd.rangeKm) + " km", size: 44) }.frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity).card()
            }
        }
        .padding(8)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                menu
                Circle().fill(statusDot).frame(width: 8, height: 8)
                wakeButton
                lowBadge
                outsideChip
            }
            .padding(.leading, 14).padding(.top, 10)
        }
    }

    private func landscapeLayout(_ s: CGSize) -> some View {
        if focus { return AnyView(focusLayout(s)) }
        return AnyView(normalLandscape(s))
    }

    private func normalLandscape(_ s: CGSize) -> some View {
        HStack(spacing: 10) {
            VStack(spacing: 10) {
                SpeedView(speed: obd.speed).frame(maxHeight: .infinity)
                PowerCard().frame(height: s.height * 0.40)
            }
            .frame(width: s.width * 0.50)
            VStack(spacing: 10) {
                EcoCard(compact: s.height < 400).frame(height: s.height * 0.52)
                AkkuCard(compact: true).frame(maxHeight: .infinity)
            }
        }
        .padding(8)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                menu
                Circle().fill(statusDot).frame(width: 8, height: 8)
                Text(obd.status).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                wakeButton
                lowBadge
                outsideChip
            }
            .frame(maxWidth: s.width * 0.50 - 10, alignment: .leading)
            .padding(.leading, 14).padding(.top, 10)
        }
    }
}

// MARK: Fehlerspeicher

struct DTCView: View {
    @EnvironmentObject var obd: OBDSession

    private func color(_ lvl: Int) -> Color { lvl >= 2 ? .red : .orange }

    var body: some View {
        let all = obd.dtcResults.flatMap { $0.faults }
        let worst = all.map { $0.level }.max() ?? 0
        NavigationStack {
            List {
                Section {
                    Button(obd.dtcBusy ? "Lese …" : "Fehlerspeicher auslesen") { obd.startDtcScan() }.disabled(obd.dtcBusy)
                    if !obd.dtcMsg.isEmpty { Text(obd.dtcMsg).font(.footnote).foregroundStyle(.secondary) }
                    if obd.dtcTime != nil {
                        HStack {
                            Circle().fill(all.isEmpty ? Color.green : color(worst)).frame(width: 14, height: 14)
                            Text(all.isEmpty ? "Keine Fehler gespeichert" : "\(all.count) Fehler, davon \(all.filter { $0.level >= 2 }.count) kritisch").bold()
                        }
                    }
                }
                ForEach(obd.dtcResults) { e in
                    Section(e.name + " (0x" + e.addr + ")") {
                        switch e.state {
                        case .none: Text("keine Antwort").foregroundStyle(.secondary)
                        case .notSupported: Text("nicht unterstützt").foregroundStyle(.secondary)
                        case .ok:
                            if e.faults.isEmpty { Text("keine Fehler").foregroundStyle(.green) }
                            ForEach(e.faults) { x in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Circle().fill(color(x.level)).frame(width: 10, height: 10)
                                        Text(x.code).font(.system(.body, design: .monospaced)).bold()
                                        Spacer()
                                        Text(x.state).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Text(x.info).font(.callout)
                                    Text(x.rate.text).font(.caption).foregroundStyle(color(x.level))
                                }
                            }
                        }
                    }
                }
                if !obd.dtcResults.isEmpty {
                    Section {
                        Button("Liste kopieren") { UIPasteboard.general.string = dtcText() }
                        Text("Grobe Einstufung, keine Werkstattdiagnose. Zeig die Liste im Zweifel einer Werkstatt. Nur Lesen – es wird nichts gelöscht.").font(.footnote)
                    }
                }
            }
            .navigationTitle("Fehlerspeicher")
        }
    }

    private func dtcText() -> String {
        var lines = ["ID.7 Fehlerspeicher " + (obd.dtcTime.map { $0.formatted() } ?? "")]
        for e in obd.dtcResults {
            lines.append("\(e.name) (0x\(e.addr)): " + (e.state == .ok ? (e.faults.isEmpty ? "keine Fehler" : "") : e.state == .notSupported ? "nicht unterstützt" : "keine Antwort"))
            for x in e.faults { lines.append("  \(x.code) \(x.hex) \(x.state) Status \(x.status) | \(x.info)") }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: Zellen

struct BatteryView: View {
    @Binding var seg: Int
    var body: some View {
        VStack(spacing: 6) {
            Picker("", selection: $seg) { Text("Zellen").tag(0); Text("Temperaturen").tag(1) }.pickerStyle(.segmented).padding(.horizontal)
            if seg == 0 { CellsView() } else { TempView() }
        }
    }
}

struct CellsView: View {
    @EnvironmentObject var obd: OBDSession

    var body: some View {
        let vs = obd.cells.compactMap { $0 }.sorted()
        let median = vs.isEmpty ? 0 : vs[vs.count / 2]
        VStack(spacing: 8) {
            HStack {
                Text("min \(vs.first.map { fmt($0, 3) } ?? "–") V")
                Spacer()
                Text("Δ \(vs.count > 1 ? fmt(((vs.last ?? 0) - (vs.first ?? 0)) * 1000, 0) : "–") mV")
                Spacer()
                Text("max \(vs.last.map { fmt($0, 3) } ?? "–") V")
            }.font(.footnote.monospacedDigit())
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 4) {
                    ForEach(0..<96, id: \.self) { i in
                        let v = obd.cells[i]
                        let dev = v.map { median - $0 } ?? 0     // wie weit unter dem Median
                        VStack(spacing: 0) {
                            Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(v.map { fmt($0, 3) } ?? "–").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RoundedRectangle(cornerRadius: 6).fill(v == nil ? Color.white.opacity(0.07) : dev > 0.030 ? Color.red.opacity(0.65) : dev > 0.015 ? Color.orange.opacity(0.6) : Color.green.opacity(0.45)))
                    }
                }
            }
            Text("Grün: unauffällig. Orange: ab 15 mV, Rot: ab 30 mV unter dem Median aller Zellen. Grau: noch kein Wert.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: Adapter / Protokoll

/// Nur diese Zeilen folgen den Live-Werten
private struct AdapterLiveRows: View {
    @EnvironmentObject var obd: OBDSession
    var body: some View {
        LabeledContent("Datenrate", value: obd.linkStats)
        LabeledContent("Kilometerstand", value: obd.odometer.map { "\(fmt($0, 0)) km (OBD)" } ?? "noch nicht gelesen")
        if obd.sleeping { Button("Auto schläft – jetzt abfragen") { obd.wake() } }
    }
}

private struct HAStatusRow: View {
    @EnvironmentObject var obd: OBDSession
    var body: some View { LabeledContent("Status", value: obd.haStatus) }
}

struct ConnectionView: View {
    let obd: OBDSession                  // ohne Beobachtung, Live-Zeilen siehe oben

    var body: some View { InnerBody(obd: obd, link: obd.link, loc: obd.locator) }

    struct InnerBody: View {
        let obd: OBDSession
        @ObservedObject var link: BLELink
        @ObservedObject var loc: RoadLocator
        @AppStorage("id7night") private var nightSetting = 0
        @AppStorage("id7focus") private var focusSetting = false
        @AppStorage("id7haurl") private var haURL = ""
        @AppStorage("id7sleep") private var sleepMode = 1
        @AppStorage("id7bms") private var bmsMode = 0
        @AppStorage("id7warn") private var warnOn = true
        @AppStorage("id7warn1") private var warn1 = 20
        @AppStorage("id7warn2") private var warn2 = 10
        @AppStorage("id7chargeAsk") private var chargeAsk = true
        @AppStorage("id7chargeLink") private var chargeLink = OBDSession.defaultChargeLink
        var body: some View {
            NavigationStack {
                List {
                    Section("Adapter") {
                        LabeledContent("Status", value: link.state.rawValue)
                        LabeledContent("Gemerkter Adapter", value: link.deviceName.isEmpty ? "keiner" : link.deviceName)
                        AdapterLiveRows()
                        if link.state != .ready { Button("Jetzt verbinden") { link.startAuto() } }
                        Button("Adapter neu suchen / wechseln") { link.forgetAndRescan() }
                    }
                    if !link.found.isEmpty && link.deviceName.isEmpty {
                        Section("Gefundene Geräte") {
                            ForEach(link.found, id: \.identifier) { p in
                                Button(p.name ?? p.identifier.uuidString) { link.connect(p) }
                            }
                        }
                    }
                    Section {
                        Toggle("Bei niedrigem Ladestand warnen", isOn: $warnOn)
                            .onChange(of: warnOn) { _, on in if on { OBDSession.requestNotificationPermission() } }
                        if warnOn {
                            Stepper("Erste Warnung bei \(warn1) %", value: $warn1, in: 5...50, step: 5)
                            Stepper("Zweite Warnung bei \(warn2) %", value: $warn2, in: 0...30, step: 5)
                        }
                        Toggle("Lade-App vorschlagen (nach Rückfrage)", isOn: $chargeAsk)
                        if chargeAsk {
                            TextField("Link der Lade-App", text: $chargeLink).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote.monospaced())
                            Button("Jetzt testen (öffnet die App)") { obd.openChargeApp() }
                        }
                    } header: { Text("Warnung") } footer: {
                        Text("Der Standard-Link startet den Kurzbefehl „Spitzenlader“ (Kurzbefehle-App, Aktion „App öffnen“). Ohne ihn öffnet sich Apple Karten mit Ladestationen. Im Hintergrund kommt die Warnung als Mitteilung.")
                    }
                    Section {
                        Picker("Nachtmodus", selection: $nightSetting) { Text("Auto").tag(0); Text("Aus").tag(1); Text("An").tag(2) }.pickerStyle(.segmented)
                        Toggle("Fokus-Modus (Tempo, Eco, Ladestand)", isOn: $focusSetting)
                    } header: { Text("Darstellung") } footer: {
                        Text("Nachtmodus „Auto“ dämpft die Anzeige, wenn das iPhone die Helligkeit in dunkler Umgebung absenkt.")
                    }
                    Section {
                        Picker("Akkuwerte abfragen", selection: $bmsMode) { Text("Sparsam").tag(0); Text("Genau").tag(1) }.pickerStyle(.segmented)
                        Picker("Wenn das Auto schläft", selection: $sleepMode) {
                            Text("Nur beim Öffnen prüfen").tag(0); Text("Alle 10 Min. prüfen").tag(1); Text("Immer abfragen").tag(2)
                        }
                    } header: { Text("Abfrage") } footer: {
                        Text("„Sparsam“ fragt Spannung und Akkutemperatur seltener ab, Tempo und Leistung bleiben so flüssig. Nach etwa 90 Sekunden ohne Antwort pausiert die Abfrage, damit die Steuergeräte schlafen können (Alarmanlage).\nDamit auch nach einem Ladestopp bei gesperrtem Display aufgezeichnet wird: Kurzbefehle → Automation → Bluetooth (Auto) oder CarPlay „verbunden“ → „Sofort ausführen“ → „Auto verbinden“.")
                    }
                    Section {
                        Toggle("Straßentyp per GPS", isOn: $loc.enabled)
                        LabeledContent("Status", value: loc.status)
                        Button("Kartencache löschen") { loc.clearCache() }
                    } header: { Text("Straßentyp") } footer: {
                        Text("An: Während der Fahrt gehen grobe Kachel-Koordinaten (~2 km) ohne Kennung an overpass-api.de (OpenStreetMap); der Server sieht die IP-Adresse. Aus: Erkennung nur über das Tempo.")
                    }
                    Section {
                        TextField("Webhook-URL", text: $haURL).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        if !haURL.isEmpty {
                            HAStatusRow()
                            Button("Verbindung testen") { obd.testHA() }
                        }
                    } header: { Text("Home Assistant (optional)") } footer: {
                        Text("Leer = es wird nichts gesendet. Gesendet wird nur die Zusammenfassung jeder beendeten Fahrt und jedes Ladevorgangs, keine Live-Werte und keine Positionsdaten. „Verbindung testen“ sendet keine Fahrzeugdaten.")
                    }
                    Section {
                        NavigationLink("Wertesuche & Mitschnitt") { LabView() }
                        NavigationLink("Protokoll") { LogView() }
                    } header: { Text("Diagnose") } footer: {
                        Text("Nur lesend: Es werden keine Werte ins Auto geschrieben und keine Fehler gelöscht.")
                    }
                }
                .navigationTitle("Adapter")
            }
        }
    }
}

struct LogView: View {
    @EnvironmentObject var obd: OBDSession
    var body: some View {
        List {
            Section {
                Button("Protokoll kopieren") { UIPasteboard.general.string = obd.logLines.joined(separator: "\n") }
            }
            ForEach(Array(obd.logLines.suffix(120).reversed().enumerated()), id: \.offset) { _, l in
                Text(l).font(.system(size: 11, design: .monospaced))
            }
        }
        .navigationTitle("Protokoll")
    }
}

// MARK: Temperaturen

struct TempView: View {
    @EnvironmentObject var obd: OBDSession

    private struct Row: Identifiable { let id: String; let label: String; let unit: String; let digits: Int }
    private let sections: [(String, [Row])] = [
        ("Akku", [Row(id: "batTemp", label: "Akku", unit: "°C", digits: 1), Row(id: "bIn", label: "Kühlmittel Ein", unit: "°C", digits: 1), Row(id: "bOut", label: "Kühlmittel Aus", unit: "°C", digits: 1)]),
        ("Antrieb", [Row(id: "mot", label: "Motor", unit: "°C", digits: 1)]),
        ("Klimaanlage", [Row(id: "acPow", label: "Kompressor", unit: "kW", digits: 1), Row(id: "acRpm", label: "Drehzahl", unit: "U/min", digits: 0),
                         Row(id: "evap", label: "Verdampfer", unit: "°C", digits: 1), Row(id: "cabin", label: "Innenraum", unit: "°C", digits: 1), Row(id: "outT", label: "Außen", unit: "°C", digits: 1)])
    ]

    private func text(_ r: Row) -> String {
        guard let v = r.id == "outT" ? obd.outsideTemp : obd.val(r.id, maxAge: 120) else { return "–" }
        if r.unit == "°C" && !(-60...200).contains(v) { return "–" }      // unplausibel
        return fmt(v, r.digits) + " " + r.unit
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                List {
                    ForEach(sections, id: \.0) { s in
                        Section(s.0) {
                            ForEach(s.1) { r in
                                LabeledContent(r.label) { Text(text(r)).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit() }
                            }
                        }
                    }
                    Section { Text("Die Werte werden nur abgefragt, solange diese Seite offen ist (die Außentemperatur immer). Die Klimawerte kommen nur bei laufender Klimaanlage; die letzte Außentemperatur bleibt bis zu 6 Stunden stehen. „–“ heißt: Das Steuergerät antwortet nicht oder der Wert ist am ID.7 nicht verfügbar.").font(.footnote) }
                }
            }
            .navigationTitle("Temperaturen")
        }
    }
}


// MARK: Labor: Wertesuche & Mitschnitt

struct LabView: View {
    @EnvironmentObject var obd: OBDSession
    @AppStorage("labGroup") private var group = "bms"
    @AppStorage("labFrom") private var from = "1E00"
    @AppStorage("labTo") private var to = "1E3F"
    @AppStorage("labTargets") private var targets = "57 101"
    @AppStorage("labTraceGroup") private var tGroup = "bms"
    @AppStorage("labDids") private var dids = "1E0E 1E0F 1E17 1E18 1E19 1E1A 1E1B 1E1C 1E3B 1E3E 028C 2A0B 189D 1620"
    @AppStorage("labInterval") private var interval = 30.0
    @AppStorage("labPreset") private var presetIdx = 0

    private static let presets: [(String, String, String)] = [("bms", "1E00", "1E3F"), ("bms", "1E00", "1EFF"), ("bms", "1F00", "1FFF"), ("bms", "7400", "74FF"), ("bms", "5100", "51FF"), ("drive", "2A00", "2AFF"), ("bms", "2A00", "2AFF")]

    var body: some View {
        List {
            Section("Wertesuche") {
                Text("Zeigt das Auto einen Wert an (z. B. Reichweite 310 km), sucht die App im gewählten Bereich nach Kennungen, die diesen Wert enthalten. Nur im Stand, nur lesend.").font(.footnote).foregroundStyle(.secondary)
                Picker("Steuergerät", selection: $group) { ForEach(["bms", "e710", "drive", "hvac"], id: \.self) { Text($0).tag($0) } }
                HStack { Text("Von"); TextField("1E00", text: $from).textInputAutocapitalization(.characters).autocorrectionDisabled(); Text("bis"); TextField("1E3F", text: $to).textInputAutocapitalization(.characters).autocorrectionDisabled() }.font(.body.monospaced())
                TextField("Gesuchte Werte (bis 4)", text: $targets).keyboardType(.numbersAndPunctuation)
                Button("Schnelllade-Suche (nächster Vorgabebereich \(presetIdx % Self.presets.count + 1)/\(Self.presets.count))") {
                    let p = Self.presets[presetIdx % Self.presets.count]; presetIdx += 1
                    group = p.0; from = p.1; to = p.2; targets = "57 101"
                    obd.startScan(group: group, from: from, to: to, targets: targets)
                }.disabled(obd.scanBusy)
                HStack {
                    Button("Suchlauf starten") { obd.startScan(group: group, from: from, to: to, targets: targets) }.disabled(obd.scanBusy)
                    Spacer()
                    Button("Abbrechen", role: .destructive) { obd.stopScan() }.disabled(!obd.scanBusy)
                }
                if !obd.scanMsg.isEmpty { Text(obd.scanMsg).font(.footnote) }
                ForEach(Array(obd.scanResults.enumerated()), id: \.offset) { _, r in Text(r).font(.system(.footnote, design: .monospaced)).textSelection(.enabled) }
                if !obd.scanResults.isEmpty { Button("Treffer kopieren") { UIPasteboard.general.string = obd.scanResults.joined(separator: "\n") } }
            }
            Section("Schnellladeschätzung") {
                Text("Schätzung aus Akkutemperatur und Ladestand, kein Messwert des Autos. Am genauesten wird sie durch abgelesene Werte: auf die Batteriekarte tippen und die kW aus dem Auto eintragen. Beim Gleichstrom-Laden gemessene Leistung kann die Schätzung nur anheben.").font(.footnote).foregroundStyle(.secondary)
                LabeledContent("Gelernte Messpunkte", value: "\(obd.chargeLearner.points)")
                LabeledContent("Eigene Autowerte", value: "\(obd.chargeLearner.car?.count ?? 0)")
                if obd.chargeLearner.points > 0 || !(obd.chargeLearner.car ?? []).isEmpty { Button("Gelerntes zurücksetzen", role: .destructive) { obd.resetChargeLearning() } }
            }
            Section("Mitschnitt") {
                Text("Schreibt in festem Takt eine Zeile mit Tempo, Ladestand, Leistung, Batterietemperatur und den gewählten Kennungen. Läuft auch während der Fahrt, ist aber nur lesend.").font(.footnote).foregroundStyle(.secondary)
                Picker("Steuergerät", selection: $tGroup) { ForEach(["bms", "e710", "drive", "hvac"], id: \.self) { Text($0).tag($0) } }
                TextField("Kennungen (4-stellig hex)", text: $dids, axis: .vertical).font(.body.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled()
                Stepper("Takt: \(Int(interval)) s", value: $interval, in: 10...120, step: 5)
                Button(obd.traceOn ? "Mitschnitt beenden" : "Mitschnitt starten") {
                    if obd.traceOn { obd.stopTrace() } else { obd.startTrace(group: tGroup, dids: dids, interval: interval) }
                }
                Text("Zeilen gespeichert: \(obd.traceCount)").font(.footnote.monospacedDigit())
                if FileManager.default.fileExists(atPath: OBDSession.traceURL.path) {
                    ShareLink("Mitschnitt teilen", item: OBDSession.traceURL)
                    Button("Mitschnitt löschen", role: .destructive) { obd.clearTrace() }
                }
            }
        }
        .navigationTitle("Labor")
    }
}
