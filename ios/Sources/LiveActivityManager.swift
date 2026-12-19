import Foundation
import ActivityKit

/// Startet, aktualisiert und beendet die Live Activity (Sperrbildschirm / Dynamic Island).
@MainActor
final class LiveActivityManager {
    private var activity: Activity<TachoAttributes>?
    private var lastState: TachoAttributes.ContentState?
    private var lastPush = Date.distantPast
    private var offlineSince: Date?

    func update(_ s: TachoAttributes.ContentState, appActive: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if activity == nil { activity = Activity<TachoAttributes>.activities.first }
        if !s.connected {
            if offlineSince == nil { offlineSince = Date() }
            if let t = offlineSince, Date().timeIntervalSince(t) > 45 { end() }
            return
        }
        offlineSince = nil
        guard activity != nil || appActive else { return }            // Start nur im Vordergrund erlaubt
        if activity == nil {
            do { activity = try Activity.request(attributes: TachoAttributes(), content: .init(state: s, staleDate: nil)) }
            catch { return }
            lastState = s; lastPush = Date(); return
        }
        let changed = s != lastState
        guard changed, Date().timeIntervalSince(lastPush) >= 1.5 else { return }
        lastState = s; lastPush = Date()
        let a = activity
        Task { await a?.update(.init(state: s, staleDate: Date().addingTimeInterval(30))) }
    }

    func end() {
        let a = activity
        activity = nil; lastState = nil; offlineSince = nil
        Task { for x in Activity<TachoAttributes>.activities where x.id == a?.id || a == nil { await x.end(nil, dismissalPolicy: .immediate) } }
    }
}
