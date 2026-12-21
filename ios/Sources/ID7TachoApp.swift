import SwiftUI
import UserNotifications

/// Tippt man auf die Warn-Mitteilung, fragt die App (noch einmal) nach, bevor sie die Lade-App öffnet.
final class NotifDelegate: NSObject, UNUserNotificationCenterDelegate {
    var onTap: (() -> Void)?
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        if r.notification.request.identifier.hasPrefix("lowsoc") { await MainActor.run { onTap?() } }
    }
}

@main
struct ID7TachoApp: App {
    @StateObject private var obd = OBDSession()
    @Environment(\.scenePhase) private var scenePhase
    private let notifDelegate = NotifDelegate()

    var body: some Scene {
        WindowGroup {
            ContentView(obd: obd)
                .environmentObject(obd)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, p in if p == .active { obd.wake(); obd.retryPendingHA() } }
                .onAppear { notifDelegate.onTap = { if OBDSession.chargeAppEnabled { obd.askChargeApp = true } }; UNUserNotificationCenter.current().delegate = notifDelegate; UIApplication.shared.isIdleTimerDisabled = true; obd.retryPendingHA();
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-landscape"), let sc = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                        sc.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                    }
                    #endif
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-demo") { return }   // kein Berechtigungsdialog in Demo/Screenshots
                    #endif
                    if !OBDSession.warnLevels().isEmpty { OBDSession.requestNotificationPermission() } }   // Display bleibt an (Halterung an der Scheibe), bis das Auto schläft
        }
    }
}
