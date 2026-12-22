import SwiftUI
import AppIntents
import UserNotifications

/// Tippt man auf die Warn-Mitteilung, fragt die App (noch einmal) nach, bevor sie die Lade-App öffnet.
final class NotifDelegate: NSObject, UNUserNotificationCenterDelegate {
    var onTap: (() -> Void)?
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        if r.notification.request.identifier.hasPrefix("lowsoc") { await MainActor.run { onTap?() } }
    }
}

/// Legt die Sitzung schon beim Start an – auch wenn iOS die App ohne Fenster im Hintergrund startet (Bluetooth, Kurzbefehl)
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = OBDSession.shared
        return true
    }
}

/// Kurzbefehl „Auto verbinden“, z. B. als Automation bei Bluetooth/CarPlay-Verbindung
struct ConnectCarIntent: AppIntent {
    static var title: LocalizedStringResource = "Auto verbinden"
    static var description = IntentDescription("Verbindet ID.7 Tacho mit dem Adapter und startet die Aufzeichnung.")
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        await OBDSession.shared.reconnect()
        return .result()
    }
}

@main
struct ID7TachoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var obd = OBDSession.shared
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
