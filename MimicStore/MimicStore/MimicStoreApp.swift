import SwiftUI

@main
struct MimicStoreApp: App {
    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    var body: some Scene {
        WindowGroup {
            DesktopView()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}
