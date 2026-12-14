import AppIntents
import ExtensionFoundation
import Foundation

/// MimicStore 的桌面图标扩展：以 App Intents 暴露「打开应用」，
/// 客体列表来自 App Group 中的精简索引（宿主安装/卸载时同步）。
@main
struct MimicLaunchExtension: AppIntentsExtension {}

struct MimicAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "应用"
    static var defaultQuery = MimicAppQuery()

    var id: String
    var name: String
    var bundleIdentifier: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(bundleIdentifier)")
    }
}

struct MimicAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MimicAppEntity] {
        let all = Self.loadIndex()
        return all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MimicAppEntity] {
        Self.loadIndex()
    }

    static func loadIndex() -> [MimicAppEntity] {
        let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: MimicAppGroupResolver.resolvedGroupID())
            ?? FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: MimicAppGroupResolver.declaredGroupID)
        guard let groupURL else { return [] }
        let file = groupURL.appendingPathComponent("mimicstore-index.json")
        guard let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([IndexEntry].self, from: data) else { return [] }
        return entries.map { MimicAppEntity(id: $0.id.uuidString, name: $0.name, bundleIdentifier: $0.bundleIdentifier) }
    }

    struct IndexEntry: Codable {
        var id: UUID
        var name: String
        var bundleIdentifier: String
        var version: String
    }
}

struct OpenMimicAppIntent: AppIntent {
    static var title: LocalizedStringResource = "打开应用"
    static var description = IntentDescription("打开 MimicStore 中安装的应用，可添加到主屏幕做桌面图标。")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "应用")
    var app: MimicAppEntity

    func perform() async throws -> some IntentResult {
        // openAppWhenRun 拉起宿主后，宿主在 scenePhase 变 active 时读这份待启动请求。
        // 解析组与声明组都写一份：SideStore 重签改写 group ID 后，解析组才是真共享容器，
        // 声明组兜底未重签场景；宿主按「解析组优先」读取并清除。
        let resolved = MimicAppGroupResolver.resolvedGroupID()
        let candidates = resolved == MimicAppGroupResolver.declaredGroupID
            ? [resolved]
            : [resolved, MimicAppGroupResolver.declaredGroupID]
        let now = Date().timeIntervalSince1970

        for groupID in candidates {
            guard let defaults = UserDefaults(suiteName: groupID) else { continue }
            defaults.set(app.id, forKey: MimicAppGroupResolver.pendingLaunchAppIDKey)
            defaults.set(now, forKey: MimicAppGroupResolver.pendingLaunchAtKey)
            defaults.synchronize()
        }
        return .result()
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
        // Create 规则返回 +1 引用：用 takeRetainedValue 接管给 ARC，
        // 并在整个读取期间保活 task，避免指针提前释放（use-after-free）。
        let task = Unmanaged<CFTypeRef>.fromOpaque(taskPtr).takeRetainedValue()

        return withExtendedLifetime(task) {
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
}
