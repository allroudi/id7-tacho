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
    switch s.hint { case 2: return .yellow; case 3: return .cyan; case 1: return .green; default: return .gray }
}
private func hintText(_ s: TachoAttributes.ContentState) -> String {
    switch s.hint {
    case 2: return "↓ \(s.delta) Tempo reduzieren"
    case 3: return "↑ +\(s.delta) Tempo erhöhen"
    case 1: return "✓ Effizient"
    default: return "Stillstand"
    }
}
private func hintShort(_ s: TachoAttributes.ContentState) -> String {
    switch s.hint { case 2: return "↓\(s.delta)"; case 3: return "↑+\(s.delta)"; case 1: return "✓"; default: return "–" }
}

struct TachoLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TachoAttributes.self) { ctx in
            let s = ctx.state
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
                Text(s.speed.map(String.init) ?? "–").font(.headline.weight(.bold)).monospacedDigit()
            } compactTrailing: {
                Text(hintShort(s)).font(.headline).foregroundStyle(hintColor(s))
            } minimal: {
                Text(s.speed.map(String.init) ?? "–").font(.caption.weight(.bold)).monospacedDigit()
            }
        }
    }
}
