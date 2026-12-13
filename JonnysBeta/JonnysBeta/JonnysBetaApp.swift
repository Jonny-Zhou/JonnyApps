import SwiftUI

@main
struct JonnysBetaApp: App {
    @StateObject private var store = RegistrationStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
