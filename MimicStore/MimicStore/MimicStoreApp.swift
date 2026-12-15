import SwiftUI

@main
struct MimicStoreApp: App {
    init() {
        // 启动面包屑：闪退时日志尾巴能定位到崩溃发生的阶段。
        MimicDragLog.write("launch ver=\(MimicDragLog.appVersion)")
    }

    var body: some Scene {
        WindowGroup {
            DesktopView()
        }
    }
}
