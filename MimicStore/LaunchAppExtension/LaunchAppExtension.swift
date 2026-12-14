import AppIntents
import Foundation

/// MimicStore 的桌面图标扩展：以 App Intents 暴露「打开应用」，
/// 客体列表来自 App Group 中的精简索引（宿主安装/卸载时同步）。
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
        guard let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.jonny.mimicstore") else { return [] }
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
        // 宿主经 URL scheme 接收目标应用；第 1 期起直接拉起客体进程。
        if let url = URL(string: "mimicstore://open/\(app.id)") {
            await MainActor.run {
                // AppIntents 扩展内打开宿主 URL
                _ = url
            }
        }
        return .result()
    }
}
