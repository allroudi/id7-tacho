import SwiftUI
import WidgetKit
import ActivityKit

@main
struct ID7WidgetBundle: WidgetBundle {
    var body: some Widget { TachoLiveActivity() }
}

private func f(_ v: Double?, _ d: Int = 0) -> String {
    guard let v else { return "–" }
    return String(format: "%.\(d)f", v).replacingOccurrences(of: ".", with: ",")
}

private func hintColor(_ s: TachoAttributes.ContentState) -> Color {
    switch s.hint { case 2: return .yellow; case 1: return .green; default: return .gray }
}
private func hintText(_ s: TachoAttributes.ContentState) -> String {
    switch s.hint {
    case 2: return "↓ \(s.delta) Tempo reduzieren"
    case 1: return "✓ Effizient"
    default: return "Stillstand"
    }
}
private func hintShort(_ s: TachoAttributes.ContentState) -> String {
    switch s.hint { case 2: return "↓\(s.delta)"; case 1: return "✓"; default: return "–" }
}

struct TachoLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TachoAttributes.self) { ctx in
            TachoActivityView(s: ctx.state)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(s.speed.map(String.init) ?? "–").font(.system(size: 40, weight: .heavy, design: .rounded)).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing) {
                        Text("\(f(s.power, 1)) kW").font(.headline).monospacedDigit()
                        Text("\(s.soc.map(String.init) ?? "–") %").font(.subheadline).foregroundStyle(.green)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(hintText(s)).font(.headline).foregroundStyle(hintColor(s))
                }
            } compactLeading: {
                // ohne aktuelles Tempo (Stand) ein Blitz als Hinweis auf die Ladeleistung rechts daneben
                if let v = s.speed { Text(String(v)).font(.headline.weight(.bold)).monospacedDigit() }
                else { Image(systemName: "bolt.fill").foregroundStyle(.cyan) }
            } compactTrailing: {
                // CarPlay zeigt diese kompakte Darstellung: Eco-Hinweis und mögliche Ladeleistung
                HStack(spacing: 4) {
                    if s.hint != 0 || s.fast == nil { Text(hintShort(s)).foregroundStyle(hintColor(s)) }
                    if let k = s.fast { Text("\(k) kW").foregroundStyle(.cyan) }
                }.font(.headline).monospacedDigit()
            } minimal: {
                Text(s.speed.map(String.init) ?? "–").font(.caption.weight(.bold)).monospacedDigit()
            }
        }
    }
}

/// Sperrbildschirm (groß) bzw. CarPlay-Übersicht (klein).
struct TachoActivityView: View {
    @Environment(\.activityFamily) private var family
    let s: TachoAttributes.ContentState

    var body: some View {
        if family == .small { small } else { medium }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(s.speed.map(String.init) ?? "–").font(.system(size: 36, weight: .heavy, design: .rounded)).monospacedDigit()
                    Text("km/h").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(s.hint == 2 ? "↓ \(abs(s.delta)) km/h" : hintText(s)).font(.headline).foregroundStyle(hintColor(s))
                    Text([s.ecoSpeed.map { "Eco \($0)" }, s.cons.map { "Ø " + f($0, 1) }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                Text(s.charging == true ? "⚡ lädt \(s.fast.map(String.init) ?? "–") kW" : "⚡ ≈ \(s.fast.map(String.init) ?? "–") kW")
                    .foregroundStyle(.cyan)
                Spacer(minLength: 4)
                Text("\(s.soc.map(String.init) ?? "–") %")
                Spacer(minLength: 4)
                Text("\(s.rangeKm.map(String.init) ?? "–") km")
            }.font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(10)
    }

    private var medium: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(s.speed.map(String.init) ?? "–").font(.system(size: 54, weight: .heavy, design: .rounded)).monospacedDigit().minimumScaleFactor(0.6)
                Text("km/h").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(hintText(s)).font(.headline).foregroundStyle(hintColor(s)).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 10) {
                    Text("\(f(s.power, 1)) kW")
                    Text("\(s.soc.map(String.init) ?? "–") %")
                    Text("\(s.rangeKm.map(String.init) ?? "–") km")
                }.font(.subheadline.weight(.semibold)).monospacedDigit()
                if let e = s.ecoSpeed { Text("Eco-Tempo \(e) km/h" + (s.eff.map { " · Effizienz \($0) %" } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}
