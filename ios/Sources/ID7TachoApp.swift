import SwiftUI

@main
struct ID7TachoApp: App {
    @StateObject private var obd = OBDSession()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(obd)
                .preferredColorScheme(.dark)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true; if !OBDSession.warnLevels().isEmpty { OBDSession.requestNotificationPermission() } }   // Display bleibt an (Halterung an der Scheibe)
        }
    }
}
