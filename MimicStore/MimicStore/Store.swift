import Foundation
import UIKit

/// MimicStore 的客体登记与安装管线。
/// 客体包落在 Documents/Apps/<uuid>/Payload/（文件 App 可见），
/// 精简索引同步到 App Group 供 LaunchAppExtension 读取。
@MainActor
final class MimicStoreStore: ObservableObject {
    static let appGroupID = "group.com.jonny.mimicstore"

    @Published var apps: [MimicApp] = []
    @Published var sources: [SubscribedSource] = []
    @Published var busyMessage: String?

    let engine: GuestEngine = PrototypeGuestEngine()

    private let fm = FileManager.default

    var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var appsRootURL: URL { documentsURL.appendingPathComponent("Apps", isDirectory: true) }
    var groupURL: URL? { fm.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) }

    init() {
        loadApps()
        loadSources()
    }

    // MARK: - 索引持久化

    private var indexFileURL: URL { documentsURL.appendingPathComponent("mimicstore-index.json") }

    func loadApps() {
        if let data = try? Data(contentsOf: indexFileURL),
           let decoded = try? JSONDecoder().decode([MimicApp].self, from: data) {
            apps = decoded.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(apps) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
        // 同步精简索引到 App Group（扩展读）
        let entries = apps.map {
            MimicAppIndexEntry(id: $0.id, name: $0.name, bundleIdentifier: $0.bundleIdentifier, version: $0.version)
        }
        if let groupURL, let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: groupURL.appendingPathComponent("mimicstore-index.json"), options: .atomic)
        }
    }

    func iconImage(for app: MimicApp) -> UIImage? {
        let url = documentsURL.appendingPathComponent(app.iconRelativePath)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func appBundleURL(for app: MimicApp) -> URL {
        documentsURL.appendingPathComponent(app.payloadRelativePath)
    }
    func dataFolderURL(for app: MimicApp) -> URL {
        documentsURL.appendingPathComponent(app.dataRelativePath)
    }

    // MARK: - 安装

    /// 从 IPA 文件安装。sourceName 为来源源名称（文件导入传 nil）。
    func installIPA(at fileURL: URL, sourceName: String?) async throws -> MimicApp {
        busyMessage = "正在安装…"
        defer { busyMessage = nil }
        let data = try Data(contentsOf: fileURL)
        let zip = try ZipArchive(data: data)

        // 找 Payload/<App>.app/Info.plist
        guard let plistEntry = zip.entries.first(where: {
            $0.path.hasPrefix("Payload/") && $0.path.hasSuffix(".app/Info.plist")
                && $0.path.split(separator: "/").count == 3
        }) else { throw InstallError.noAppBundle }
        let plistData = try zip.data(for: plistEntry)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw InstallError.badInfoPlist
        }
        let bundleName = plistEntry.path.split(separator: "/")[1]  // "<App>.app"
        let name = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String) ?? String(bundleName.dropLast(4))
        let version = (plist["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (plist["CFBundleVersion"] as? String) ?? ""
        let bid = (plist["CFBundleIdentifier"] as? String) ?? "unknown"
        let executable = (plist["CFBundleExecutable"] as? String) ?? ""
        let minOS = (plist["MinimumOSVersion"] as? String) ?? ""

        // 同 BID 已安装则先卸载旧版（覆盖安装，保留数据文件夹）
        let existing = apps.first { $0.bundleIdentifier == bid }
        let id = existing?.id ?? UUID()
        let appRoot = appsRootURL.appendingPathComponent(id.uuidString, isDirectory: true)
        let payloadDir = appRoot.appendingPathComponent("Payload", isDirectory: true)
        try? fm.removeItem(at: payloadDir)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appRoot.appendingPathComponent("Data", isDirectory: true),
                               withIntermediateDirectories: true)

        // 解包 Payload/<App>.app/** （跳过 __MACOSX 等杂项）
        var totalSize: Int64 = 0
        for entry in zip.entries where entry.path.hasPrefix("Payload/\(bundleName)/") {
            try zip.extract(entry: entry, to: appRoot)
            totalSize += Int64(entry.uncompressedSize)
        }

        // 图标：散装 PNG 优先（Assets.car 提取在第 1 期补，见 PLAN.md）
        if let iconData = extractIcon(zip: zip, bundleName: String(bundleName), plist: plist) {
            try? iconData.write(to: appRoot.appendingPathComponent("icon.png"), options: .atomic)
        }

        let app = MimicApp(
            id: id, name: name, version: version, buildVersion: build,
            bundleIdentifier: bid, executableName: executable, minimumOSVersion: minOS,
            installedAt: Date(), sourceName: sourceName,
            appBundleName: String(bundleName), sizeBytes: totalSize)

        // 签名管线（原型期为空转，第 1 期接 ZSign）
        try await engine.sign(appBundleAt: appBundleURL(for: app))

        if let existing, let idx = apps.firstIndex(of: existing) {
            apps[idx] = app
        } else {
            apps.append(app)
        }
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        persist()
        return app
    }

    private func extractIcon(zip: ZipArchive, bundleName: String, plist: [String: Any]) -> Data? {
        var candidates: [String] = []
        if let icons = plist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            for f in files {
                candidates.append("Payload/\(bundleName)/\(f)@3x.png")
                candidates.append("Payload/\(bundleName)/\(f)@2x.png")
                candidates.append("Payload/\(bundleName)/\(f).png")
            }
        }
        // 兜底：包内任意 AppIcon*.png，取最大的
        let loose = zip.entries
            .filter { $0.path.hasPrefix("Payload/\(bundleName)/") && $0.path.lowercased().contains("appicon") && $0.path.hasSuffix(".png") }
            .sorted { $0.uncompressedSize > $1.uncompressedSize }
        candidates += loose.map { $0.path }
        for path in candidates {
            if let entry = zip.entries.first(where: { $0.path == path }),
               let data = try? zip.data(for: entry) {
                return data
            }
        }
        return nil
    }

    // MARK: - 卸载

    func uninstall(app: MimicApp) {
        let appRoot = appsRootURL.appendingPathComponent(app.id.uuidString)
        try? fm.removeItem(at: appRoot)
        apps.removeAll { $0.id == app.id }
        persist()
    }

    // MARK: - 源管理

    private var sourcesFileURL: URL { documentsURL.appendingPathComponent("mimicstore-sources.json") }

    func loadSources() {
        if let data = try? Data(contentsOf: sourcesFileURL),
           let decoded = try? JSONDecoder().decode([SubscribedSource].self, from: data) {
            sources = decoded
        } else {
            sources = [SubscribedSource(urlString: "https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json",
                                        name: "热门软件合集")]
            persistSources()
        }
    }

    private func persistSources() {
        if let data = try? JSONEncoder().encode(sources) {
            try? data.write(to: sourcesFileURL, options: .atomic)
        }
    }

    func addSource(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sources.contains(where: { $0.urlString == trimmed }) else { return }
        sources.append(SubscribedSource(urlString: trimmed))
        persistSources()
    }

    func removeSource(_ source: SubscribedSource) {
        sources.removeAll { $0.id == source.id }
        persistSources()
    }

    func fetchSource(_ source: SubscribedSource) async throws -> AltSource {
        guard let url = URL(string: source.urlString) else { throw InstallError.badSourceURL }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(AltSource.self, from: data)
        if let idx = sources.firstIndex(where: { $0.id == source.id }) {
            sources[idx].name = decoded.name
            sources[idx].lastFetchedAt = Date()
            persistSources()
        }
        return decoded
    }

    /// 从源下载并安装一个应用。
    func downloadAndInstall(sourceApp: AltSourceApp, sourceName: String) async throws -> MimicApp {
        guard let latest = sourceApp.latestVersion, let url = URL(string: latest.downloadURL) else {
            throw InstallError.badSourceURL
        }
        busyMessage = "正在下载 \(sourceApp.name)…"
        defer { busyMessage = nil }
        let (tempURL, _) = try await URLSession.shared.download(from: url)
        let ipaURL = fm.temporaryDirectory.appendingPathComponent("\(sourceApp.bundleIdentifier).ipa")
        try? fm.removeItem(at: ipaURL)
        try fm.moveItem(at: tempURL, to: ipaURL)
        defer { try? fm.removeItem(at: ipaURL) }
        return try await installIPA(at: ipaURL, sourceName: sourceName)
    }
}

enum InstallError: Error, LocalizedError {
    case noAppBundle
    case badInfoPlist
    case badSourceURL

    var errorDescription: String? {
        switch self {
        case .noAppBundle: return "IPA 里找不到应用包（Payload/*.app）"
        case .badInfoPlist: return "应用包的 Info.plist 无法解析"
        case .badSourceURL: return "源地址或下载地址无效"
        }
    }
}
