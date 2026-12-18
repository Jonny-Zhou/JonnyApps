import SwiftUI

@main
struct SourceBoxApp: App {
    @StateObject private var store = SourceStore()
    @StateObject private var downloads = DownloadEngine()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        URLCache.shared.memoryCapacity = 16 * 1024 * 1024
        URLCache.shared.diskCapacity = 64 * 1024 * 1024
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(downloads)
                .task {
                    downloads.onJobCompleted = { job in
                        Task { @MainActor in
                            await DispatchCoordinator.shared.dispatch(job: job, store: store, downloads: downloads)
                        }
                    }
                    DispatchCoordinator.shared.checkPendingResults(store: store, downloads: downloads)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        store.refreshInstalled()
                        DispatchCoordinator.shared.checkPendingResults(store: store, downloads: downloads)
                    }
                }
        }
    }
}
