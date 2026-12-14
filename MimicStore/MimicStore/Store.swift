//
//  Store.swift
//  MimicStore
//
//  MimicStore — 以 TrollStore 式面板管理客体应用的容器
//  Copyright (C) 2026 Jonny
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU Affero General Public License for more details.
//

import Combine
import Foundation
import UIKit

/// MimicStore 的客体登记与安装管线。
/// 客体包落在 Documents/Apps/<uuid>/Payload/（文件 App 可见），
/// 精简索引同步到 App Group 供 LaunchAppExtension 读取。
/// 0.2.0 起接入 LiveGuestEngine：安装后签名、打开/关闭客体、运行状态镜像。
@MainActor
final class MimicStoreStore: ObservableObject {
    static let appGroupID = "group.com.jonny.mimicstore"

    @Published var apps: [MimicApp] = []
    @Published var sources: [SubscribedSource] = []
    /// 源下载记录（「源」页下载分段），最新在前，最多保留 30 条。
    @Published var sourceDownloads: [SourceDownload] = []
    @Published var busyMessage: String?

    /// 引擎运行状态的镜像（Combine 同步），界面直接读这里。
    @Published var runningIDs: Set<UUID> = []
    @Published var activeGuestID: UUID?
    /// 证书经 URL 回调更新时递增，设置页据此刷新证书状态。
    @Published var certificateVersion = 0
    /// 签名未完成、等待补签的客体集合（持久化在 defaults "mimicstore-needs-sign"）。
    @Published private(set) var needsSignIDs: Set<UUID> = []

    let engine = LiveGuestEngine()

    private let fm = FileManager.default
    private var cancellables = Set<AnyCancellable>()
    private let needsSignKey = "mimicstore-needs-sign"

    var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var appsRootURL: URL { documentsURL.appendingPathComponent("Apps", isDirectory: true) }
    var tweaksURL: URL { documentsURL.appendingPathComponent("Tweaks", isDirectory: true) }
    var groupURL: URL? {
        fm.containerURL(forSecurityApplicationGroupIdentifier: MimicSigner.resolvedAppGroupID())
            ?? fm.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID)
    }

    init() {
        loadNeedsSign()
        loadApps()
        loadSources()
        try? fm.createDirectory(at: tweaksURL, withIntermediateDirectories: true)
        bindEngine()
        // 启动时校验全部客体签名，失效的自动重签（见签名日志）。
        Task {
            await engine.verifyAndRepairSignatures(apps: apps)
            refreshNeedsSignFromEngine()
        }
    }

    private func bindEngine() {
        engine.$runningIDs
            .sink { [weak self] value in
                MainActor.assumeIsolated { self?.runningIDs = value }
            }
            .store(in: &cancellables)
        engine.$activeGuestID
            .sink { [weak self] value in
                MainActor.assumeIsolated { self?.activeGuestID = value }
            }
            .store(in: &cancellables)
    }

    // MARK: - 待签名登记

    func needsSign(app: MimicApp) -> Bool {
        needsSignIDs.contains(app.id)
    }

    private func loadNeedsSign() {
        let stored = UserDefaults.standard.stringArray(forKey: needsSignKey) ?? []
        needsSignIDs = Set(stored.compactMap { UUID(uuidString: $0) })
    }

    private func persistNeedsSign() {
        UserDefaults.standard.set(needsSignIDs.map { $0.uuidString }, forKey: needsSignKey)
    }

    private func setNeedsSign(_ id: UUID, _ flag: Bool) {
        if flag { needsSignIDs.insert(id) } else { needsSignIDs.remove(id) }
        persistNeedsSign()
    }

    /// 按引擎的实际校验结果刷新待签名集合（重签后调用）。
    /// 容器内运行跳过校验，保留既有登记。
    func refreshNeedsSignFromEngine() {
        if HostEnvironment.isGuestHosted { return }
        var refreshed = Set<UUID>()
        for app in apps where engine.needsSigning(app: app) {
            refreshed.insert(app.id)
        }
        needsSignIDs = refreshed
        persistNeedsSign()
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
    func tweaksURL(for app: MimicApp) -> URL {
        appsRootURL.appendingPathComponent(app.id.uuidString, isDirectory: true)
            .appendingPathComponent("Tweaks", isDirectory: true)
    }

    // MARK: - 安装

    /// 从 IPA 文件安装。sourceName 为来源源名称（文件导入传 nil）。
    /// 签名在登记前尝试：没证书或签名失败时照样登记，标记待签名，
    /// 等导入证书后在打开前补签（或设置页一键重签）。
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
        try? fm.createDirectory(at: appRoot.appendingPathComponent("Tweaks", isDirectory: true),
                                withIntermediateDirectories: true)

        // 解包 Payload/<App>.app/** （跳过 __MACOSX 等杂项）
        var totalSize: Int64 = 0
        for entry in zip.entries where entry.path.hasPrefix("Payload/\(bundleName)/") {
            try zip.extract(entry: entry, to: appRoot)
            totalSize += Int64(entry.uncompressedSize)
        }

        // 图标：散装 PNG 优先（Assets.car 提取后续补，见 PLAN.md）
        if let iconData = extractIcon(zip: zip, bundleName: String(bundleName), plist: plist) {
            try? iconData.write(to: appRoot.appendingPathComponent("icon.png"), options: .atomic)
        }

        let app = MimicApp(
            id: id, name: name, version: version, buildVersion: build,
            bundleIdentifier: bid, executableName: executable, minimumOSVersion: minOS,
            installedAt: Date(), sourceName: sourceName,
            appBundleName: String(bundleName), sizeBytes: totalSize)

        // 签名管线：成功清掉待签名标记；失败不阻断登记，留待补签。
        do {
            busyMessage = "正在签名 \(name)…"
            try await engine.sign(appBundleAt: appBundleURL(for: app))
            setNeedsSign(id, false)
        } catch {
            setNeedsSign(id, true)
            SignLog.append("安装 \(name)：签名未完成（\(error.localizedDescription)），已登记为待签名")
        }

        if let existing, let idx = apps.firstIndex(of: existing) {
            apps[idx] = app
        } else {
            apps.append(app)
        }
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        persist()
        return app
    }

    /// 从直链下载 IPA 并安装。
    func installFromLink(urlString: String) async throws -> MimicApp {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw InstallError.badSourceURL
        }
        busyMessage = "正在下载…"
        defer { busyMessage = nil }
        let (tempURL, response) = try await URLSession.shared.download(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw InstallError.downloadFailed("服务器返回 \(http.statusCode)")
        }
        let ipaURL = fm.temporaryDirectory.appendingPathComponent("mimic-\(UUID().uuidString).ipa")
        try? fm.removeItem(at: ipaURL)
        try fm.moveItem(at: tempURL, to: ipaURL)
        defer { try? fm.removeItem(at: ipaURL) }
        return try await installIPA(at: ipaURL, sourceName: nil)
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

    // MARK: - 运行控制（界面动作）

    /// 打开客体：待签名时先补签（无证书直接抛错引导去设置页导入）。
    /// 容器内运行直接给出容器模式提示，不走签名/启动路径。
    func launchApp(_ app: MimicApp) async throws {
        if HostEnvironment.isGuestHosted {
            throw LiveGuestEngineError.containerMode
        }
        if needsSign(app: app) {
            guard engine.hasCertificate else {
                throw LiveGuestEngineError.noCertificate
            }
            busyMessage = "正在签名 \(app.name)…"
            defer { busyMessage = nil }
            try await engine.sign(appBundleAt: appBundleURL(for: app))
            setNeedsSign(app.id, false)
        }
        busyMessage = "正在打开 \(app.name)…"
        defer { busyMessage = nil }
        try await engine.launch(app: app)
    }

    func terminateApp(_ app: MimicApp) async throws {
        try await engine.terminate(app: app)
    }

    /// 显示客体界面：运行中直接切前台，未运行走完整启动流程。
    func showGuest(_ app: MimicApp) {
        if engine.isRunning(app: app) {
            engine.bringToFront(app: app)
        } else {
            Task { try? await launchApp(app) }
        }
    }

    /// 隐藏客体界面（进程继续运行）。
    func hideGuest() {
        engine.backgroundActiveGuest()
    }

    func hostViewController(for app: MimicApp) -> UIViewController? {
        engine.hostViewController(for: app.id)
    }

    /// 重新签名全部应用（设置页按钮）：校验 + 补签后刷新待签名集合。
    func resignAllApps() async {
        busyMessage = "正在重新签名…"
        defer { busyMessage = nil }
        await engine.verifyAndRepairSignatures(apps: apps)
        refreshNeedsSignFromEngine()
    }

    // MARK: - 卸载

    func uninstall(app: MimicApp) {
        if engine.isRunning(app: app) {
            Task { try? await engine.terminate(app: app) }
        }
        setNeedsSign(app.id, false)
        let appRoot = appsRootURL.appendingPathComponent(app.id.uuidString)
        try? fm.removeItem(at: appRoot)
        apps.removeAll { $0.id == app.id }
        persist()
    }

    // MARK: - 源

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

    /// 从源下载并安装一个应用，进度登记到 sourceDownloads 供下载分段显示。
    func downloadAndInstall(sourceApp: AltSourceApp, sourceName: String) async throws -> MimicApp {
        guard let latest = sourceApp.latestVersion, let url = URL(string: latest.downloadURL) else {
            throw InstallError.badSourceURL
        }
        let recordID = UUID()
        sourceDownloads.insert(SourceDownload(
            id: recordID, name: sourceApp.name, bundleIdentifier: sourceApp.bundleIdentifier,
            sourceName: sourceName, version: latest.version, downloadURL: latest.downloadURL,
            iconURL: sourceApp.iconURL, state: .downloading, updatedAt: Date()), at: 0)
        if sourceDownloads.count > 30 { sourceDownloads.removeLast(sourceDownloads.count - 30) }
        do {
            busyMessage = "正在下载 \(sourceApp.name)…"
            let (tempURL, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw InstallError.downloadFailed("服务器返回 \(http.statusCode)")
            }
            let ipaURL = fm.temporaryDirectory.appendingPathComponent("\(sourceApp.bundleIdentifier).ipa")
            try? fm.removeItem(at: ipaURL)
            try fm.moveItem(at: tempURL, to: ipaURL)
            defer { try? fm.removeItem(at: ipaURL) }
            updateDownload(recordID, state: .installing)
            let installed = try await installIPA(at: ipaURL, sourceName: sourceName)
            updateDownload(recordID, state: .done)
            busyMessage = nil
            return installed
        } catch {
            updateDownload(recordID, state: .failed(error.localizedDescription))
            busyMessage = nil
            throw error
        }
    }

    private func updateDownload(_ id: UUID, state: SourceDownload.State) {
        guard let idx = sourceDownloads.firstIndex(where: { $0.id == id }) else { return }
        sourceDownloads[idx].state = state
        sourceDownloads[idx].updatedAt = Date()
    }
}

enum InstallError: Error, LocalizedError {
    case noAppBundle
    case badInfoPlist
    case badSourceURL
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAppBundle: return "IPA 里找不到应用包（Payload/*.app）"
        case .badInfoPlist: return "应用包的 Info.plist 无法解析"
        case .badSourceURL: return "源地址或下载地址无效"
        case .downloadFailed(let detail): return "下载失败：\(detail)"
        }
    }
}


/// 一次源下载的记录（「源」页下载分段）。
struct SourceDownload: Identifiable, Equatable {
    enum State: Equatable {
        case downloading, installing, done, failed(String)
    }

    let id: UUID
    var name: String
    var bundleIdentifier: String
    var sourceName: String
    var version: String
    var downloadURL: String
    var iconURL: String?
    var state: State
    var updatedAt: Date
}
