import SwiftUI

@main
struct MimicStoreApp: App {
    @StateObject private var store = MimicStoreStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onOpenURL { url in
                    guard url.scheme == "mimicstore" else { return }
                    if url.host == "certificate" {
                        handleCertificateCallback(url)
                        return
                    }
                    // mimicstore://open/<uuid> —— 桌面图标直达入口。
                    guard url.host == "open",
                          let uuid = UUID(uuidString: url.lastPathComponent) else { return }
                    openApp(uuid: uuid)
                }
                .onAppear { checkPendingLaunch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { checkPendingLaunch() }
        }
    }

    /// SideStore/AltStore 证书导出回调：mimicstore://certificate?cert=<base64>&password=<密码>。
    private func handleCertificateCallback(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let values = Dictionary(items.map { ($0.name.lowercased(), $0.value ?? "") },
                                uniquingKeysWith: { first, _ in first })
        guard let encoded = values["cert"]?.removingPercentEncoding,
              let data = Data(base64Encoded: encoded) else {
            SignLog.append("证书回调解析失败：缺少有效的 cert 参数")
            return
        }
        let password = values["password"] ?? ""
        CertificateStore.save(data: data, password: password)
        SignLog.append("已通过安装工具回调更新证书")
        store.certificateVersion += 1
    }

    private func openApp(uuid: UUID) {
        Task { @MainActor in
            guard let app = store.apps.first(where: { $0.id == uuid }) else { return }
            if store.runningIDs.contains(app.id) {
                store.showGuest(app)
            } else {
                try? await store.launchApp(app)
            }
        }
    }

    /// LaunchAppExtension 经 App Group 留下的待启动请求：
    /// 120 秒内有效，读到即清除，避免重复拉起。
    private func checkPendingLaunch() {
        let resolved = MimicAppGroupResolver.resolvedGroupID()
        let candidates = resolved == MimicAppGroupResolver.declaredGroupID
            ? [resolved]
            : [resolved, MimicAppGroupResolver.declaredGroupID]

        for groupID in candidates {
            guard let defaults = UserDefaults(suiteName: groupID),
                  let idString = defaults.string(forKey: MimicAppGroupResolver.pendingLaunchAppIDKey)
            else { continue }

            let writtenAt = defaults.double(forKey: MimicAppGroupResolver.pendingLaunchAtKey)
            defaults.removeObject(forKey: MimicAppGroupResolver.pendingLaunchAppIDKey)
            defaults.removeObject(forKey: MimicAppGroupResolver.pendingLaunchAtKey)
            defaults.synchronize()

            let age = Date().timeIntervalSince1970 - writtenAt
            guard writtenAt > 0, age >= 0, age < 120,
                  let uuid = UUID(uuidString: idString) else { continue }
            // 容器内运行没有客体运行时：消费掉请求并记日志，不尝试拉起。
            if HostEnvironment.isGuestHosted {
                SignLog.append("容器内运行，忽略桌面图标启动请求")
                return
            }
            openApp(uuid: uuid)
            return
        }
    }
}

// MARK: - App Group 解析（SideStore 重签会改写 group ID）
//
// 注意：不要在这里用 @_silgen_name 直连 SecTask 私有符号自行解析 entitlements。
// 0.2.0 曾这样写且有 use-after-free（takeRetainedValue 后立即释放又继续使用 task），
// 在容器客体环境下启动即闪退。统一走 MimicSigner 的 dlsym 实现（释放顺序正确）。

enum MimicAppGroupResolver {
    static let declaredGroupID = "group.com.jonny.mimicstore"
    static let pendingLaunchAppIDKey = "MimicPendingLaunchAppID"
    static let pendingLaunchAtKey = "MimicPendingLaunchAt"

    /// 读自身 entitlements 里的 application-groups，取真正被授权的 group；
    /// 读不到或容器不存在时退回声明值。实现见 MimicSigner（dlsym + 正确释放顺序）。
    static func resolvedGroupID() -> String {
        let group = MimicSigner.resolvedAppGroupID()
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
            return group
        }
        return declaredGroupID
    }
}

// 0.2.1 重新触发构建（runner 排队未分配）
