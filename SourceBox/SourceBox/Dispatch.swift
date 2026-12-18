import CryptoKit
import Foundation
import Network
import Security
import UIKit

enum ContainerKind: String, CaseIterable, Sendable {
    case zContainer
    case liveContainer

    var displayName: String {
        switch self {
        case .zContainer: return "zContainer"
        case .liveContainer: return "LiveContainer"
        }
    }

    var scheme: String {
        switch self {
        case .zContainer: return "zcontainer"
        case .liveContainer: return "livecontainer"
        }
    }
}

enum DispatchOutcome: Sendable {
    case sentToZeus(requestID: UUID)
    case openedDeepLink(container: ContainerKind)
    case shared
    case failed(String)

    var message: String {
        switch self {
        case .sentToZeus: return "已发送到 zContainer，等待安装确认"
        case .openedDeepLink(let c): return "已发送到 \(c.displayName) 安装"
        case .shared: return "已通过分享发送"
        case .failed(let m): return m
        }
    }
}

/// Detects LC/ZC, reads installed apps, and dispatches downloaded IPAs to a
/// container install entry. Never touches signing.
@MainActor
final class ContainerBridge {
    static let shared = ContainerBridge()

    private var localServer: LocalFileServer?

    var availableContainers: [ContainerKind] {
        ContainerKind.allCases.filter { kind in
            guard let url = URL(string: kind.scheme + "://") else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    var preferredContainer: ContainerKind? {
        let available = availableContainers
        if available.contains(.zContainer) { return .zContainer }
        return available.first
    }

    // MARK: Installed apps

    /// Current installed set. A successfully read host manifest or
    /// guest Applications scan is authoritative: an app missing
    /// from it is uninstalled, and historical dispatch records
    /// must not resurrect it as 已安装 (the 1.0.10 stale-state
    /// bug). Records only fill the gap when no authoritative
    /// source is readable, plus a short grace window right after
    /// an install while the host manifest catches up.
    func scanInstalledApps(records: [String: DispatchRecord]) -> [String: InstalledApp] {
        let zeus = zeusInstalledApps()
        let guest = guestScannedApps()
        var result: [String: InstalledApp] = [:]
        for app in zeus ?? [] {
            result[app.bundleIdentifier] = app
        }
        for app in guest ?? [] where result[app.bundleIdentifier] == nil {
            result[app.bundleIdentifier] = app
        }
        let hasAuthoritativeSource = zeus != nil || guest != nil
        let graceCutoff = Date().addingTimeInterval(-120)
        for record in records.values where record.succeeded && result[record.bundleIdentifier] == nil {
            if hasAuthoritativeSource && record.finishedAt < graceCutoff { continue }
            result[record.bundleIdentifier] = InstalledApp(
                bundleIdentifier: record.bundleIdentifier,
                name: record.bundleIdentifier,
                version: record.version,
                build: record.build,
                folder: nil,
                origin: .record
            )
        }
        return result
    }

    /// zContainer's Apps.json in the shared Zeus app group.
    /// Nil when the manifest is unreadable/undecodable (no
    /// authoritative answer); a decoded manifest is authoritative
    /// even when its app list is empty.
    func zeusInstalledApps() -> [InstalledApp]? {
        guard let root = zeusGroupRoot() else { return nil }
        let manifestURL = root
            .appending(path: "zContainer", directoryHint: .isDirectory)
            .appending(path: "Apps.json", directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: manifestURL),
              data.count <= 1024 * 1024 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(ZeusManifest.self, from: data) else { return nil }
        var apps = manifest.apps.map {
            InstalledApp(
                bundleIdentifier: $0.bundleIdentifier,
                name: $0.name,
                version: $0.version,
                build: $0.build,
                folder: $0.folder,
                origin: .zContainer
            )
        }
        for bid in manifest.withheldBundleIdentifiers where !apps.contains(where: { $0.bundleIdentifier == bid }) {
            apps.append(InstalledApp(bundleIdentifier: bid, name: bid, version: nil, build: nil, folder: nil, origin: .zContainer))
        }
        return apps
    }

    /// When SourceBox runs as a guest, the host's Applications folder may be
    /// reachable from the shared sandbox. Walk up from Documents looking for
    /// an Applications directory of .app bundles. Bounded and fail-closed.
    /// Nil when no readable Applications folder with parseable bundles
    /// was found (no authoritative answer).
    func guestScannedApps() -> [InstalledApp]? {
        let fm = FileManager.default
        guard let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        var candidates: [URL] = []
        var cursor: URL? = documents
        for _ in 0..<5 {
            guard let dir = cursor else { break }
            candidates.append(dir.appending(path: "Applications", directoryHint: .isDirectory))
            cursor = dir.deletingLastPathComponent()
        }
        candidates.append(documents.appending(path: "Applications", directoryHint: .isDirectory))

        for folder in candidates {
            guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            let bundles = entries.filter { $0.pathExtension == "app" }
            guard !bundles.isEmpty else { continue }
            var apps: [InstalledApp] = []
            for bundle in bundles.prefix(500) {
                let plistURL = bundle.appending(path: "Info.plist", directoryHint: .notDirectory)
                guard let data = try? Data(contentsOf: plistURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let bid = plist["CFBundleIdentifier"] as? String else { continue }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? bundle.deletingPathExtension().lastPathComponent
                apps.append(InstalledApp(
                    bundleIdentifier: bid,
                    name: name,
                    version: plist["CFBundleShortVersionString"] as? String,
                    build: plist["CFBundleVersion"] as? String,
                    folder: bundle.lastPathComponent,
                    origin: .liveContainer
                ))
            }
            if !apps.isEmpty { return apps }
        }
        return nil
    }

    var isRunningAsGuest: Bool {
        guestScannedApps() != nil || zeusGroupRoot() != nil
    }

    // MARK: Zeus group

    func zeusGroupRoot() -> URL? {
        let fm = FileManager.default
        for candidate in zeusGroupCandidates() {
            if let url = fm.containerURL(forSecurityApplicationGroupIdentifier: candidate) {
                return url
            }
        }
        return nil
    }

    private func zeusGroupCandidates() -> [String] {
        let base = "group.app.reiko.zeus"
        var candidates: [String] = []
        if let team = teamIdentifier() {
            candidates.append(base + "." + team)
        }
        candidates.append(base)
        return candidates
    }

    /// The signing team, read from the keychain access-group seed (the same
    /// fallback LiveContainer uses). Installers append the team to the
    /// requested app-group name, so the shared group is base + "." + team.
    private func teamIdentifier() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "sourcebox-bundle-seed",
            kSecAttrService as String: "",
            kSecReturnAttributes as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            status = SecItemAdd(query as CFDictionary, &result)
        }
        guard status == errSecSuccess, let dict = result as? [String: Any] else { return nil }
        SecItemDelete(query as CFDictionary)
        guard let accessGroup = dict[kSecAttrAccessGroup as String] as? String else { return nil }
        return accessGroup.components(separatedBy: ".").first
    }

    // MARK: Dispatch

    func dispatch(fileURL: URL, app: CatalogApp, version: AltVersion, installed: InstalledApp?) async -> DispatchOutcome {
        guard let container = preferredContainer else {
            return .failed("未检测到 zContainer 或 LiveContainer，请先安装容器，或用分享发送")
        }
        return await dispatch(fileURL: fileURL, app: app, version: version, installed: installed, to: container)
    }

    func dispatch(fileURL: URL, app: CatalogApp, version: AltVersion, installed: InstalledApp?, to container: ContainerKind) async -> DispatchOutcome {
        if app.app.bundleIdentifier == SelfUpdate.bundleID {
            return await dispatchSelfUpdate(fileURL: fileURL, version: version.version, build: version.buildVersion, installed: installed)
        }
        switch container {
        case .zContainer:
            if let outcome = await dispatchViaZeus(fileURL: fileURL, app: app, version: version, installed: installed) {
                return outcome
            }
            return await dispatchViaLocalServer(fileURL: fileURL, container: .zContainer)
        case .liveContainer:
            if isRunningAsGuest {
                let encoded = fileURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? fileURL.absoluteString
                if let url = URL(string: "livecontainer://install?url=\(encoded)&silent=1") {
                    let opened = await UIApplication.shared.open(url)
                    if opened { return .openedDeepLink(container: .liveContainer) }
                }
            }
            return await dispatchViaLocalServer(fileURL: fileURL, container: .liveContainer)
        }
    }

    /// Dispatch for link downloads (no catalog entry): identity comes from
    /// the IPA's own Info.plist. Without a bundle ID the Zeus path is
    /// skipped and the loopback deep link carries the install.
    func dispatchLink(fileURL: URL, bundleID: String?, name: String, installed: InstalledApp?, version: String? = nil, build: String? = nil) async -> DispatchOutcome {
        if bundleID == SelfUpdate.bundleID {
            return await dispatchSelfUpdate(fileURL: fileURL, version: version, build: build, installed: installed)
        }
        guard let container = preferredContainer else {
            return .failed("未检测到 zContainer 或 LiveContainer，请先安装容器，或用分享发送")
        }
        switch container {
        case .zContainer:
            if let bundleID,
               let outcome = await dispatchViaZeus(fileURL: fileURL, bundleID: bundleID, name: name, installed: installed) {
                return outcome
            }
            return await dispatchViaLocalServer(fileURL: fileURL, container: .zContainer)
        case .liveContainer:
            if isRunningAsGuest {
                let encoded = fileURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? fileURL.absoluteString
                if let url = URL(string: "livecontainer://install?url=\(encoded)&silent=1") {
                    let opened = await UIApplication.shared.open(url)
                    if opened { return .openedDeepLink(container: .liveContainer) }
                }
            }
            return await dispatchViaLocalServer(fileURL: fileURL, container: .liveContainer)
        }
    }

    /// Self-update dispatch: SourceBox cannot replace its own running
    /// bundle, and the loopback file server would die with this process,
    /// so the only valid route is a Zeus request the host carries out
    /// after terminating this guest. No deep-link/local-server fallback.
    func dispatchSelfUpdate(fileURL: URL, version: String?, build: String?, installed: InstalledApp?) async -> DispatchOutcome {
        guard zeusGroupRoot() != nil else {
            return .failed("自更新需要 zContainer 宿主完成：请在 zContainer 里打开盒子后再更新（盒子不能在运行中替换自己）")
        }
        guard let outcome = await dispatchViaZeus(
            fileURL: fileURL,
            bundleID: SelfUpdate.bundleID,
            name: "盒子",
            installed: installed,
            selfUpdate: true,
            expectedVersion: version,
            expectedBuild: build
        ) else {
            return .failed("未能把更新交给 zContainer，请确认 zContainer 可打开后重试")
        }
        return outcome
    }

    private func dispatchViaZeus(fileURL: URL, app: CatalogApp, version: AltVersion, installed: InstalledApp?) async -> DispatchOutcome? {
        await dispatchViaZeus(fileURL: fileURL, bundleID: app.app.bundleIdentifier, name: app.app.name, installed: installed)
    }

    private func dispatchViaZeus(fileURL: URL, bundleID: String, name: String, installed: InstalledApp?, selfUpdate: Bool = false, expectedVersion: String? = nil, expectedBuild: String? = nil) async -> DispatchOutcome? {
        guard let root = zeusGroupRoot() else { return nil }
        let fm = FileManager.default
        let requestID = UUID()
        let requestsRoot = root
            .appending(path: "Zeus", directoryHint: .isDirectory)
            .appending(path: "Requests", directoryHint: .isDirectory)
        let staging = requestsRoot.appending(path: ".staging-" + requestID.uuidString, directoryHint: .isDirectory)
        let final = requestsRoot.appending(path: requestID.uuidString, directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let payload = staging.appending(path: "app.ipa", directoryHint: .notDirectory)
            try fm.copyItem(at: fileURL, to: payload)
            let attrs = try fm.attributesOfItem(atPath: payload.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let hash = try sha256(of: payload)
            let request = ZeusRequestPayload(
                format: 1,
                id: requestID.uuidString,
                kind: "app",
                createdAt: Date(),
                payload: "app.ipa",
                bundleIdentifier: bundleID,
                name: String(name.prefix(512)),
                replacesFolder: installed?.folder,
                size: size,
                sha256: hash,
                silent: true,
                terminateRunning: true,
                selfUpdate: selfUpdate ? true : nil,
                requesterBundleIdentifier: selfUpdate ? SelfUpdate.bundleID : nil,
                relaunchAfterInstall: selfUpdate ? true : nil,
                expectedVersion: selfUpdate ? expectedVersion : nil,
                expectedBuild: selfUpdate ? expectedBuild : nil
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(request)
            try data.write(to: staging.appending(path: "request.json", directoryHint: .notDirectory), options: [.atomic])
            try fm.moveItem(at: staging, to: final)
        } catch {
            try? fm.removeItem(at: staging)
            return nil
        }
        guard let url = URL(string: "zcontainer://zeus-request?id=\(requestID.uuidString)") else { return nil }
        let opened = await UIApplication.shared.open(url)
        return opened ? .sentToZeus(requestID: requestID) : nil
    }

    // MARK: Host device info (UDID auto-fetch)
    //
    // Protocol with the zContainer host (ZC .9):
    // - Host maintains `zContainer/DeviceInfo.json` in the Zeus group:
    //   {"udid": "<device UDID>", "updatedAt": "<ISO8601>"} — written when
    //   pairing info is known and refreshed on change.
    // - SourceBox can also send a Zeus request with kind "device-info"
    //   (no payload file); the host rewrites DeviceInfo.json and drops a
    //   Result. SourceBox polls the file briefly after sending.

    private struct DeviceInfoPayload: Decodable {
        var udid: String?
        var UDID: String?
        var deviceUDID: String?
    }

    /// UDID the host has published into the shared group, if any.
    func hostDeviceUDID() -> String? {
        guard let root = zeusGroupRoot() else { return nil }
        let url = root
            .appending(path: "zContainer", directoryHint: .isDirectory)
            .appending(path: "DeviceInfo.json", directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: url), data.count <= 64 * 1024,
              let payload = try? JSONDecoder().decode(DeviceInfoPayload.self, from: data) else { return nil }
        let value = payload.udid ?? payload.UDID ?? payload.deviceUDID
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// Outcome of a host UDID request, typed so the UI can say the right
    /// thing: hosts before 2.0.0.9 don't know the device-info request
    /// kind and answer "无法读取 Zeus 发送的内容" — that is an upgrade
    /// prompt, not a pairing problem.
    enum HostUDIDResult {
        case found(String)
        case hostTooOld(hostVersion: String?)
        case unavailable
    }

    /// The host version from zContainer/Apps.json (nil when unreadable).
    func hostVersion() -> String? {
        guard let root = zeusGroupRoot() else { return nil }
        let url = root
            .appending(path: "zContainer", directoryHint: .isDirectory)
            .appending(path: "Apps.json", directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: url), data.count <= 1024 * 1024,
              let manifest = try? JSONDecoder().decode(ZeusManifest.self, from: data) else { return nil }
        return manifest.hostVersion
    }

    /// Whether the host predates the device-info channel (2.0.0.9).
    /// Unknown versions are treated as current — the request result
    /// decides then.
    func hostPredatesDeviceInfo() -> Bool {
        guard let version = hostVersion() else { return false }
        let parts = version.split(separator: ".").map { Int($0) ?? 0 }
        let required = [2, 0, 0, 9]
        for i in 0..<max(parts.count, required.count) {
            let have = i < parts.count ? parts[i] : 0
            let need = i < required.count ? required[i] : 0
            if have != need { return have < need }
        }
        return false
    }

    /// Asks the host for the device UDID: returns the published value when
    /// present, otherwise sends a device-info Zeus request and polls.
    func requestHostDeviceUDID() async -> HostUDIDResult {
        if let existing = hostDeviceUDID() { return .found(existing) }
        if hostPredatesDeviceInfo() {
            return .hostTooOld(hostVersion: hostVersion())
        }
        guard let root = zeusGroupRoot() else { return .unavailable }
        let fm = FileManager.default
        let requestID = UUID()
        let requestsRoot = root
            .appending(path: "Zeus", directoryHint: .isDirectory)
            .appending(path: "Requests", directoryHint: .isDirectory)
        let staging = requestsRoot.appending(path: ".staging-" + requestID.uuidString, directoryHint: .isDirectory)
        let final = requestsRoot.appending(path: requestID.uuidString, directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let request = ZeusRequestPayload(
                format: 1,
                id: requestID.uuidString,
                kind: "device-info",
                createdAt: Date(),
                payload: "",
                bundleIdentifier: nil,
                name: nil,
                replacesFolder: nil,
                size: nil,
                sha256: nil,
                silent: true,
                terminateRunning: false
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(request).write(
                to: staging.appending(path: "request.json", directoryHint: .notDirectory),
                options: [.atomic]
            )
            try fm.moveItem(at: staging, to: final)
        } catch {
            try? fm.removeItem(at: staging)
            return .unavailable
        }
        if let url = URL(string: "zcontainer://zeus-request?id=\(requestID.uuidString)") {
            _ = await UIApplication.shared.open(url)
        }
        for _ in 0..<12 {
            try? await Task.sleep(for: .seconds(1))
            if let udid = hostDeviceUDID() { return .found(udid) }
            // A failed result with no DeviceInfo.json means the host
            // couldn't answer: an unreadable failure is the pre-.9
            // unknown-kind rejection; anything else is pairing state.
            if let result = zeusResult(requestID: requestID),
               !result.succeeded, result.outcome != "completed" {
                if hostPredatesDeviceInfo() {
                    return .hostTooOld(hostVersion: hostVersion())
                }
                return .unavailable
            }
        }
        return hostPredatesDeviceInfo() ? .hostTooOld(hostVersion: hostVersion()) : .unavailable
    }

    func zeusResult(requestID: UUID) -> ZeusResultPayload? {
        guard let root = zeusGroupRoot() else { return nil }
        let url = root
            .appending(path: "zContainer", directoryHint: .isDirectory)
            .appending(path: "Results", directoryHint: .isDirectory)
            .appending(path: requestID.uuidString, directoryHint: .notDirectory)
            .appendingPathExtension("json")
        guard let data = try? Data(contentsOf: url), data.count <= 64 * 1024 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ZeusResultPayload.self, from: data)
    }

    private func dispatchViaLocalServer(fileURL: URL, container: ContainerKind) async -> DispatchOutcome {
        let server = LocalFileServer(fileURL: fileURL)
        localServer = server
        do {
            let port = try await server.start()
            let localURL = "http://127.0.0.1:\(port)/app.ipa"
            let encoded = localURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? localURL
            guard let url = URL(string: "\(container.scheme)://install?url=\(encoded)&silent=1") else {
                server.stop()
                return .failed("安装链接生成失败")
            }
            let opened = await UIApplication.shared.open(url)
            if !opened {
                server.stop()
                return .failed("无法打开 \(container.displayName)")
            }
            // Keep serving until the container fetched the file or timeout.
            Task { @MainActor in
                await server.waitUntilServedOrTimeout(seconds: 180)
                server.stop()
                if self.localServer === server { self.localServer = nil }
            }
            return .openedDeepLink(container: container)
        } catch {
            return .failed("本地派发服务启动失败：\(error.localizedDescription)")
        }
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Zeus payloads

private struct ZeusRequestPayload: Encodable {
    var format: Int
    var id: String
    var kind: String
    var createdAt: Date
    var payload: String
    var bundleIdentifier: String?
    var name: String?
    var replacesFolder: String?
    var size: Int64?
    var sha256: String?
    /// Ask the host to install without a confirmation dialog (the user
    /// already tapped 安装/更新 in SourceBox). Additive: hosts that don't
    /// know the field ignore it.
    var silent: Bool
    /// Ask the host to quit the running guest before replacing it.
    var terminateRunning: Bool
    /// Self-update protocol (SourceBox updating itself, ZC 2.0.0.9):
    /// the requester is the target. The host must copy the payload out of
    /// the group first, terminate the requesting guest (including a
    /// classic-mode running copy, not only multitasking windows), swap
    /// the bundle, write the Result, then relaunch the target so the new
    /// build can reconcile. On failure after termination the host
    /// relaunches the old build. Absent/false for ordinary installs;
    /// older hosts ignore these fields and still get silent +
    /// terminateRunning behavior.
    var selfUpdate: Bool? = nil
    var requesterBundleIdentifier: String? = nil
    var relaunchAfterInstall: Bool? = nil
    var expectedVersion: String? = nil
    var expectedBuild: String? = nil
}

struct ZeusResultPayload: Decodable, Sendable {
    var format: Int?
    var id: UUID
    var outcome: String
    var message: String?
    var bundleIdentifier: String?
    var version: String?
    var build: String?
    var finishedAt: Date?

    var succeeded: Bool { outcome == "added" || outcome == "replaced" }
}

private struct ZeusManifest: Decodable {
    var apps: [ZeusManifestApp]
    var withheldBundleIdentifiers: [String]
    var hostVersion: String? = nil

    private enum CodingKeys: String, CodingKey { case apps, withheldBundleIdentifiers, host }
    private enum HostKeys: String, CodingKey { case version }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = try c.decodeIfPresent([ZeusManifestApp].self, forKey: .apps) ?? []
        withheldBundleIdentifiers = try c.decodeIfPresent([String].self, forKey: .withheldBundleIdentifiers) ?? []
        if let host = try? c.nestedContainer(keyedBy: HostKeys.self, forKey: .host) {
            hostVersion = try? host.decodeIfPresent(String.self, forKey: .version)
        }
    }
}

private struct ZeusManifestApp: Decodable {
    var bundleIdentifier: String
    var folder: String?
    var name: String
    var version: String?
    var build: String?
}

// MARK: - One-shot loopback file server

final class LocalFileServer: @unchecked Sendable {
    private let fileURL: URL
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.jonny.sourcebox.localserver")
    private var servedContinuation: CheckedContinuation<Void, Never>?
    private var served = false

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed {
                        resumed = true
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitUntilServedOrTimeout(seconds: TimeInterval) async {
        if served { return }
        await withCheckedContinuation { continuation in
            servedContinuation = continuation
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.finishWaiting()
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        finishWaiting()
    }

    private func finishWaiting() {
        if let continuation = servedContinuation {
            servedContinuation = nil
            continuation.resume()
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            guard request.contains("/app.ipa") else {
                let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            self.sendFile(on: connection)
        }
    }

    private func sendFile(on connection: NWConnection) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL),
              let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            connection.cancel()
            return
        }
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil else {
                connection.cancel()
                return
            }
            self?.sendChunks(handle: handle, on: connection)
        })
    }

    private func sendChunks(handle: FileHandle, on connection: NWConnection) {
        guard let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty else {
            try? handle.close()
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { [weak self] _ in
                connection.cancel()
                self?.served = true
                self?.finishWaiting()
            })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendChunks(handle: handle, on: connection)
        })
    }
}
