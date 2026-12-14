import SwiftUI

@main
struct MimicStoreApp: App {
    @StateObject private var store = MimicStoreStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onOpenURL { url in
                    // mimicstore://open/<uuid> —— 桌面图标直达入口。
                    // 第 1 期客体运行时接通后，这里改为直接拉起客体进程。
                    guard url.scheme == "mimicstore", url.host == "open",
                          let uuid = UUID(uuidString: url.lastPathComponent) else { return }
                    NotificationCenter.default.post(
                        name: Notification.Name("MimicStoreOpenApp"), object: uuid)
                }
        }
    }
}
