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
                    // mimicstore://open/<uuid> —— 桌面图标直达入口。
                    guard url.scheme == "mimicstore", url.host == "open",
                          let uuid = UUID(uuidString: url.lastPathComponent) else { return }
                    openApp(uuid: uuid)
                }
                .onAppear { checkPendingLaunch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { checkPendingLaunch() }
        }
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
            openApp(uuid: uuid)
            return
        }
    }
}

// MARK: - App Group 解析（SideStore 重签会改写 group ID）

@_silgen_name("SecTaskCreateFromSelf")
private func mimicSecTaskCreateFromSelf(_ allocator: UnsafeRawPointer?) -> UnsafeMutableRawPointer?

@_silgen_name("SecTaskCopyValueForEntitlement")
private func mimicSecTaskCopyValueForEntitlement(
    _ task: UnsafeMutableRawPointer,
    _ entitlement: CFString,
    _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?
) -> Unmanaged<CFTypeRef>?

enum MimicAppGroupResolver {
    static let declaredGroupID = "group.com.jonny.mimicstore"
    static let pendingLaunchAppIDKey = "MimicPendingLaunchAppID"
    static let pendingLaunchAtKey = "MimicPendingLaunchAt"

    /// 读自身 entitlements 里的 application-groups，取真正被授权的 group；
    /// 读不到或容器不存在时退回声明值。
    static func resolvedGroupID() -> String {
        if let group = entitlementGroupID(),
           FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
            return group
        }
        return declaredGroupID
    }

    private static func entitlementGroupID() -> String? {
        guard let taskPtr = mimicSecTaskCreateFromSelf(nil) else { return nil }
        // Create 规则返回 +1 引用：用 takeRetainedValue 接管给 ARC 自动释放。
        _ = Unmanaged<CFTypeRef>.fromOpaque(taskPtr).takeRetainedValue()

        var error: Unmanaged<CFError>?
        guard let value = mimicSecTaskCopyValueForEntitlement(
            taskPtr,
            "com.apple.security.application-groups" as CFString,
            &error
        )?.takeRetainedValue() else {
            error?.release()
            return nil
        }

        let groups = (value as? NSArray)?.compactMap { $0 as? String } ?? []
        return groups.first(where: { $0.contains("mimicstore") }) ?? groups.first
    }
}
