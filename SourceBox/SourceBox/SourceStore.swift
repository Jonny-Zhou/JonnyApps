import Foundation

/// Download-task wrapper reporting progress; used for source fetches so
/// multi-MB store payloads transfer in bulk with a visible progress value.
private final class SourceDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var onProgress: ((Double) -> Void)?
    private var lastPublished = -1.0

    func download(request: URLRequest, session: URLSession, onProgress: @escaping (Double) -> Void) async throws -> (URL, URLResponse) {
        self.onProgress = onProgress
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let task = session.downloadTask(with: request)
            task.delegate = self
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        if fraction - lastPublished >= 0.05 {
            lastPublished = fraction
            onProgress?(fraction)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temp file dies when this callback returns; move it out first.
        let moved = FileManager.default.temporaryDirectory.appending(path: "sourcebox-fetch-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: location, to: moved)
            if let response = downloadTask.response {
                continuation?.resume(returning: (moved, response))
            } else {
                continuation?.resume(throwing: URLError(.badServerResponse))
            }
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}

/// Owns source records, fetched source payloads (disk cache with TTL),
/// installed-app state, and dispatch records.
@MainActor
final class SourceStore: ObservableObject {
    @Published private(set) var records: [SourceRecord] = [] { didSet { catalogDirty = true } }
    @Published private(set) var payloads: [UUID: AltSource] = [:] { didSet { catalogDirty = true } }
    @Published private(set) var refreshing: Set<UUID> = []
    /// Download progress (0...1) per refreshing source; nil when unknown.
    @Published private(set) var refreshProgress: [UUID: Double] = [:]
    @Published private(set) var installed: [String: InstalledApp] = [:] { didSet { catalogDirty = true } }
    @Published var globalError: String?
    /// Device UDID used for UDID self-sign stores (persisted).
    @Published var deviceUDID: String = "" {
        didSet { UserDefaults.standard.set(deviceUDID, forKey: udidKey) }
    }

    private(set) var dispatchRecords: [String: DispatchRecord] = [:]

    static let defaultSourceURL = "https://raw.githubusercontent.com/Jonny-Zhou/Source/release/apps.json"
    private let cacheTTL: TimeInterval = 6 * 60 * 60
    private let recordsKey = "sourcebox.records.v1"
    private let dispatchKey = "sourcebox.dispatch.v1"
    private let seededKey = "sourcebox.seeded.v1"
    private let udidKey = "sourcebox.udid.v1"

    // Catalog cache: rebuilding + sorting tens of thousands of apps on every
    // view access was the main jank source with big sources. Rebuild only
    // when records/payloads/installed change.
    private var catalogDirty = true
    private var cachedCatalog: [CatalogApp] = []
    private var cachedUpdates: [CatalogApp] = []
    private var cachedUpToDate: [CatalogApp] = []
    private var cachedIgnored: [CatalogApp] = []

    /// Update-ignore state: whole apps (by group key) and single versions.
    @Published private(set) var ignoredAppKeys: Set<String> = [] { didSet { catalogDirty = true } }
    @Published private(set) var skippedVersions: [String: String] = [:] { didSet { catalogDirty = true } }
    private let ignoredAppsKey = "sourcebox.ignoredApps.v1"
    private let skippedVersionsKey = "sourcebox.skippedVersions.v1"

    init() {
        deviceUDID = UserDefaults.standard.string(forKey: udidKey) ?? ""
        ignoredAppKeys = Set(UserDefaults.standard.stringArray(forKey: ignoredAppsKey) ?? [])
        skippedVersions = UserDefaults.standard.dictionary(forKey: skippedVersionsKey) as? [String: String] ?? [:]
        loadRecords()
        loadDispatchRecords()
        if !UserDefaults.standard.bool(forKey: seededKey) {
            UserDefaults.standard.set(true, forKey: seededKey)
            if records.isEmpty {
                addSource(urlString: Self.defaultSourceURL, refresh: false)
            }
        }
        // Parse cached payloads off the main actor so a 10 MB store source
        // never blocks first frame.
        Task { await loadCachedPayloads() }
        refreshInstalled()
    }

    // MARK: Derived catalog

    var catalog: [CatalogApp] {
        rebuildCatalogIfNeeded()
        return cachedCatalog
    }

    var updates: [CatalogApp] {
        rebuildCatalogIfNeeded()
        return cachedUpdates
    }

    var upToDate: [CatalogApp] {
        rebuildCatalogIfNeeded()
        return cachedUpToDate
    }

    /// Installed apps whose updates are ignored/skipped (for restore UI).
    var ignoredUpdates: [CatalogApp] {
        rebuildCatalogIfNeeded()
        return cachedIgnored
    }

    // MARK: Update ignore

    func ignoreApp(_ entry: CatalogApp) {
        ignoredAppKeys.insert(entry.groupKey)
        UserDefaults.standard.set(Array(ignoredAppKeys), forKey: ignoredAppsKey)
    }

    func unignoreApp(_ entry: CatalogApp) {
        ignoredAppKeys.remove(entry.groupKey)
        skippedVersions[entry.groupKey] = nil
        UserDefaults.standard.set(Array(ignoredAppKeys), forKey: ignoredAppsKey)
        UserDefaults.standard.set(skippedVersions, forKey: skippedVersionsKey)
    }

    func skipVersion(_ entry: CatalogApp) {
        guard let best = entry.bestDownloadableVersion else { return }
        skippedVersions[entry.groupKey] = best.version
        UserDefaults.standard.set(skippedVersions, forKey: skippedVersionsKey)
    }

    func isIgnored(_ entry: CatalogApp) -> Bool {
        ignoredAppKeys.contains(entry.groupKey)
    }

    func skippedVersion(_ entry: CatalogApp) -> String? {
        skippedVersions[entry.groupKey]
    }

    private func rebuildCatalogIfNeeded() {
        guard catalogDirty else { return }
        catalogDirty = false
        // Flatten every enabled source's apps, then group the same app
        // across sources into one entry (bundle ID when present; UDID-store
        // apps by cleaned name + major version, joining a bundle-ID group
        // when name and version line match).
        var entries: [CatalogApp] = []
        for record in records where record.enabled {
            guard let source = payloads[record.id] else { continue }
            for app in source.apps where app.latest != nil {
                entries.append(CatalogApp(app: app, sourceID: record.id, sourceName: source.name, sourceTint: source.tintColor))
            }
        }
        var groups: [String: [CatalogApp]] = [:]
        var bidGroupByName: [String: String] = [:]
        for entry in entries where !entry.app.isStoreApp {
            let key = "bid:" + entry.app.bundleIdentifier
            groups[key, default: []].append(entry)
            bidGroupByName[CatalogApp.normalizedName(entry.app.name)] = key
        }
        for entry in entries where entry.app.isStoreApp {
            let nameKey = CatalogApp.normalizedName(entry.app.name)
            if let bidKey = bidGroupByName[nameKey],
               let representative = groups[bidKey]?.first,
               CatalogApp.versionsSimilar(entry.latest?.version, representative.latest?.version) {
                groups[bidKey, default: []].append(entry)
            } else {
                let key = "name:" + nameKey + "|" + CatalogApp.majorVersion(entry.latest?.version)
                groups[key, default: []].append(entry)
            }
        }
        var primaries: [CatalogApp] = []
        primaries.reserveCapacity(groups.count)
        for (key, members) in groups {
            var primary = members.max { a, b in
                let sa = CatalogApp.entryScore(a), sb = CatalogApp.entryScore(b)
                if sa.0 != sb.0 { return sa.0 < sb.0 }
                if sa.1 != sb.1 { return sa.1 < sb.1 }
                return VersionCompare.compare(sa.2, sb.2) == .orderedAscending
            } ?? members[0]
            primary.groupKey = key
            primary.alternates = members
                .filter { $0.id != primary.id }
                .sorted { VersionCompare.compare($0.latest?.version ?? "", $1.latest?.version ?? "") == .orderedDescending }
            primaries.append(primary)
        }
        cachedCatalog = primaries.sorted { $0.app.name.localizedCompare($1.app.name) == .orderedAscending }
        var upd: [CatalogApp] = []
        var fresh: [CatalogApp] = []
        var ignored: [CatalogApp] = []
        for entry in cachedCatalog {
            guard let installedApp = entry.groupMembers.compactMap({ installed[$0.app.bundleIdentifier] }).first,
                  let installedVersion = installedApp.version else { continue }
            if ignoredAppKeys.contains(entry.groupKey) {
                ignored.append(entry)
                continue
            }
            guard let best = entry.bestDownloadableVersion else {
                fresh.append(entry)
                continue
            }
            if VersionCompare.isNewer(version: best.version, build: best.buildVersion, than: installedVersion, installedBuild: installedApp.build) {
                if skippedVersions[entry.groupKey] == best.version {
                    ignored.append(entry)
                } else {
                    upd.append(entry)
                }
            } else {
                fresh.append(entry)
            }
        }
        cachedUpdates = upd
        cachedUpToDate = fresh
        cachedIgnored = ignored
    }

    func installState(for entry: CatalogApp, downloads: DownloadEngine) -> AppInstallState {
        let members = entry.groupMembers
        for member in members {
            if let latest = member.latest,
               let job = downloads.job(forBundleID: member.app.bundleIdentifier, version: latest.version) {
                switch job.state {
                case .downloading: return .downloading(progress: downloads.progress[job.id] ?? 0)
                case .queued, .paused: return .queued
                default: break
                }
            }
        }
        if entry.groupLocked { return .locked }
        guard let installedApp = members.compactMap({ installed[$0.app.bundleIdentifier] }).first else {
            return .notInstalled
        }
        guard let installedVersion = installedApp.version, let best = entry.bestDownloadableVersion else {
            return .installed
        }
        if VersionCompare.isNewer(version: best.version, build: best.buildVersion, than: installedVersion, installedBuild: installedApp.build) {
            return .updateAvailable(installedVersion: installedVersion)
        }
        return .installed
    }

    /// Installed record for any member of the entry's group.
    func installedApp(for entry: CatalogApp) -> InstalledApp? {
        entry.groupMembers.compactMap { installed[$0.app.bundleIdentifier] }.first
    }

    // MARK: Source management

    /// Normalizes pasted source links: unwraps altstore:// / sidestore://
    /// deep links and converts GitHub blob/raw page URLs to raw file URLs.
    static func normalizedSourceURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return trimmed }
        if let scheme = url.scheme?.lowercased(), scheme == "altstore" || scheme == "sidestore" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let inner = components.queryItems?.first(where: { $0.name == "url" })?.value,
               !inner.isEmpty {
                return normalizedSourceURLString(inner)
            }
            return trimmed
        }
        if url.host?.lowercased() == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 5, parts[2] == "blob" || parts[2] == "raw" {
                let rest = parts.dropFirst(3).joined(separator: "/")
                return "https://raw.githubusercontent.com/\(parts[0])/\(parts[1])/\(rest)"
            }
        }
        return trimmed
    }

    func addSource(urlString: String, refresh: Bool = true) {
        let trimmed = Self.normalizedSourceURLString(urlString)
        guard let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http" else {
            globalError = "源地址无效，请输入 http(s) 链接"
            return
        }
        if records.contains(where: { $0.urlString == trimmed }) {
            globalError = "这个源已经添加过了"
            return
        }
        let record = SourceRecord(
            id: UUID(),
            urlString: trimmed,
            isLocalFile: false,
            enabled: true,
            addedAt: Date(),
            lastFetchedAt: nil,
            lastError: nil
        )
        records.append(record)
        saveRecords()
        if refresh {
            Task { await refreshSource(record.id, force: true) }
        }
    }

    func addLocalSource(data: Data, suggestedName: String) {
        do {
            let source = try SourceParser.parse(data, fallbackName: suggestedName)
            let record = SourceRecord(
                id: UUID(),
                urlString: "local://" + suggestedName,
                isLocalFile: true,
                enabled: true,
                addedAt: Date(),
                lastFetchedAt: Date(),
                lastError: nil
            )
            records.append(record)
            payloads[record.id] = source
            writeCache(data, for: record.id)
            saveRecords()
        } catch let parseError as SourceParseError {
            globalError = "导入失败：\(parseError.userMessage)"
        } catch {
            globalError = "导入失败：不是有效的 AltSource JSON（\(error.localizedDescription)）"
        }
    }

    func deleteSource(_ record: SourceRecord) {
        records.removeAll { $0.id == record.id }
        payloads[record.id] = nil
        try? FileManager.default.removeItem(at: cacheURL(for: record.id))
        saveRecords()
    }

    func setEnabled(_ record: SourceRecord, _ enabled: Bool) {
        guard let idx = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[idx].enabled = enabled
        saveRecords()
        if enabled {
            Task { await refreshSource(record.id, force: false) }
        }
    }

    func moveSources(fromOffsets: IndexSet, toOffset: Int) {
        records.move(fromOffsets: fromOffsets, toOffset: toOffset)
        saveRecords()
    }

    func sourceName(for record: SourceRecord) -> String {
        payloads[record.id]?.name ?? record.url?.host ?? record.urlString
    }

    // MARK: Fetching

    func refreshAll(force: Bool = false) async {
        let targets = records.filter { $0.enabled && !$0.isLocalFile }
        await withTaskGroup(of: Void.self) { group in
            var iterator = targets.makeIterator()
            var running = 0
            func enqueueNext() {
                guard let record = iterator.next() else { return }
                running += 1
                group.addTask { await self.refreshSource(record.id, force: force) }
            }
            for _ in 0..<min(3, targets.count) { enqueueNext() }
            for await _ in group {
                running -= 1
                enqueueNext()
            }
        }
        refreshInstalled()
    }

    /// UDID that applies to a source: per-source override, else global.
    func effectiveUDID(for record: SourceRecord) -> String? {
        let raw = (record.udid?.isEmpty == false ? record.udid : nil) ?? (deviceUDID.isEmpty ? nil : deviceUDID)
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Saves a UDID for a store source and refreshes it so unlocked download
    /// URLs come back.
    func setUDID(_ udid: String, for record: SourceRecord) {
        let trimmed = udid.trimmingCharacters(in: .whitespacesAndNewlines)
        deviceUDID = trimmed
        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            records[idx].udid = trimmed.isEmpty ? nil : trimmed
            records[idx].etag = nil
            records[idx].lastModified = nil
        }
        saveRecords()
        Task { await refreshSource(record.id, force: true) }
    }

    // MARK: UDID store unlock

    enum UnlockOutcome: Sendable {
        case bound(message: String)
        case rejected(message: String)
        case failed(String)
    }

    /// Binds a UDID to a store with an unlock code, in-app. Both 91Sign and
    /// 聚合 implement the same contract (verified live 2026-12-18):
    /// GET <sourceURL>?udid=<UDID>&code=<CODE> returns JSON whose `message`
    /// contains 成功 on success （解锁码不存在 etc. otherwise). After binding,
    /// a plain ?udid= refresh returns filled download URLs.
    func unlockStore(record: SourceRecord, udid: String, code: String) async -> UnlockOutcome {
        let cleanUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanUDID.isEmpty, !cleanCode.isEmpty else {
            return .failed("UDID 和解锁码都要填")
        }
        guard let base = record.url else { return .failed("源地址无效") }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        items.removeAll { $0.name == "udid" || $0.name == "code" }
        items.append(URLQueryItem(name: "udid", value: cleanUDID))
        items.append(URLQueryItem(name: "code", value: cleanCode))
        components?.queryItems = items
        guard let url = components?.url else { return .failed("解锁地址生成失败") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await Self.fetchSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return .failed("解锁服务器无响应")
            }
            let message = Self.unlockMessage(from: data)
            if message.contains("成功") {
                setUDID(cleanUDID, for: record)
                if let idx = records.firstIndex(where: { $0.id == record.id }) {
                    records[idx].unlockCode = cleanCode
                    saveRecords()
                }
                return .bound(message: message)
            }
            return .rejected(message: message.isEmpty ? "解锁失败" : message)
        } catch {
            return .failed("网络错误，请重试（\(error.localizedDescription)）")
        }
    }

    private static func unlockMessage(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let message = object["message"] as? String { return message }
            if let msg = object["msg"] as? String { return msg }
        }
        return String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Binding state for UI: bound when a UDID is saved and the latest
    /// payload actually carries downloadable store apps.
    func unlockState(for record: SourceRecord) -> String {
        guard effectiveUDID(for: record) != nil else { return "未绑定 UDID" }
        guard let source = payloads[record.id], source.isStore else { return "已填写 UDID" }
        let downloadable = source.apps.filter { $0.latest?.isDownloadable == true }.count
        if downloadable > 0 { return "已绑定 · \(downloadable) 个软件可下载" }
        return "已填写 UDID · 尚未解锁（需要解锁码绑定）"
    }

    /// Fetch URL for a record: UDID stores get ?udid= appended once known.
    private func fetchURL(for record: SourceRecord) -> URL? {
        guard let url = record.url else { return nil }
        guard record.isStore, let udid = effectiveUDID(for: record) else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        items.removeAll { $0.name == "udid" }
        items.append(URLQueryItem(name: "udid", value: udid))
        components?.queryItems = items
        return components?.url ?? url
    }

    /// GitHub-hosted sources get mirror fallbacks when the direct route
    /// fails or stalls (common on CN networks).
    private func candidateURLs(for url: URL) -> [URL] {
        var urls = [url]
        let host = url.host?.lowercased() ?? ""
        if host == "raw.githubusercontent.com" || host == "github.com" {
            for mirror in ["https://gh-proxy.com/", "https://ghfast.top/", "https://mirror.ghproxy.com/"] {
                if let mirrored = URL(string: mirror + url.absoluteString) {
                    urls.append(mirrored)
                }
            }
        }
        return urls
    }

    func refreshSource(_ id: UUID, force: Bool) async {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[idx]
        guard record.enabled, !record.isLocalFile, let url = fetchURL(for: record) else { return }
        if !force, let last = record.lastFetchedAt, Date().timeIntervalSince(last) < cacheTTL, payloads[id] != nil {
            return
        }
        if refreshing.contains(id) { return }
        refreshing.insert(id)
        defer {
            refreshing.remove(id)
            refreshProgress[id] = nil
        }
        do {
            let (data, etag, lastModified, notModified) = try await fetchSourceData(url: url, record: record)
            if notModified {
                if let i = records.firstIndex(where: { $0.id == id }) {
                    records[i].lastFetchedAt = Date()
                    records[i].lastError = nil
                }
                saveRecords()
                return
            }
            guard let data else { throw StoreError.badResponse }
            let fallback = record.url?.host
            let source = try await Task.detached(priority: .userInitiated) {
                try SourceParser.parse(data, fallbackName: fallback)
            }.value
            payloads[id] = source
            writeCache(data, for: id)
            if let i = records.firstIndex(where: { $0.id == id }) {
                records[i].lastFetchedAt = Date()
                records[i].lastError = nil
                records[i].etag = etag
                records[i].lastModified = lastModified
                records[i].isStore = source.isStore
                records[i].lastBytes = Int64(data.count)
            }
            saveRecords()
        } catch {
            if let i = records.firstIndex(where: { $0.id == id }) {
                records[i].lastError = errorMessage(error)
            }
            saveRecords()
        }
    }

    /// Session tuned for slow store servers (e.g. NAS-hosted sources on
    /// nonstandard ports): long resource budget, keep-alive, gzip handled
    /// by URLSession automatically.
    private static let fetchSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 600
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// One fetch with conditional validators + mirror fallback chain +
    /// retry with backoff. The body streams in with progress so multi-MB
    /// store sources never sit on a single opaque wait.
    /// Returns (data, etag, lastModified, notModified).
    private func fetchSourceData(url: URL, record: SourceRecord) async throws -> (Data?, String?, String?, Bool) {
        var lastError: Error = StoreError.badResponse
        // Large sources (known from the last fetch, or any UDID store) get a
        // longer inactivity budget: NAS-hosted stores stall while generating.
        let isLarge = record.isStore || (record.lastBytes ?? 0) > 2_000_000
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(attempt == 1 ? 2 : 5))
            }
            for candidate in candidateURLs(for: url) {
                do {
                    var request = URLRequest(url: candidate)
                    request.timeoutInterval = candidate == url ? (isLarge ? 90 : 30) : 20
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
                    if candidate == url {
                        if let etag = record.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
                        if let modified = record.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
                    }
                    let (data, http) = try await streamData(request: request, sourceID: record.id)
                    if http.statusCode == 304 {
                        return (nil, record.etag, record.lastModified, true)
                    }
                    guard (200...299).contains(http.statusCode) else {
                        throw StoreError.http(http.statusCode)
                    }
                    return (data, http.value(forHTTPHeaderField: "ETag"), http.value(forHTTPHeaderField: "Last-Modified"), false)
                } catch let storeError as StoreError {
                    lastError = storeError
                    if case .http(let code) = storeError, (400...499).contains(code) {
                        throw storeError
                    }
                    continue
                } catch {
                    lastError = error
                    continue
                }
            }
        }
        throw lastError
    }

    /// Downloads a response body via a download task (bulk transfer, not
    /// per-byte), publishing progress for the source card.
    private func streamData(request: URLRequest, sourceID: UUID) async throws -> (Data, HTTPURLResponse) {
        let downloader = SourceDownloader()
        let (fileURL, response) = try await downloader.download(request: request, session: Self.fetchSession) { [weak self] fraction in
            Task { @MainActor in self?.refreshProgress[sourceID] = fraction }
        }
        guard let http = response as? HTTPURLResponse else { throw StoreError.badResponse }
        let data = try Data(contentsOf: fileURL)
        try? FileManager.default.removeItem(at: fileURL)
        return (data, http)
    }

    private func errorMessage(_ error: Error) -> String {
        if let storeError = error as? StoreError {
            return storeError.message
        }
        if let parseError = error as? SourceParseError {
            return parseError.userMessage
        }
        if error is DecodingError {
            return "源数据解析失败（格式不正确）"
        }
        return error.localizedDescription
    }

    enum StoreError: Error {
        case badResponse
        case http(Int)

        var message: String {
            switch self {
            case .badResponse: return "源服务器无响应"
            case .http(let code): return "源服务器返回 \(code)"
            }
        }
    }

    // MARK: Installed state

    func refreshInstalled() {
        installed = ContainerBridge.shared.scanInstalledApps(records: dispatchRecords)
    }

    func recordDispatch(bundleID: String, version: String, build: String?, container: String, succeeded: Bool) {
        dispatchRecords[bundleID] = DispatchRecord(
            bundleIdentifier: bundleID,
            version: version,
            build: build,
            container: container,
            succeeded: succeeded,
            finishedAt: Date()
        )
        if let data = try? JSONEncoder().encode(dispatchRecords) {
            UserDefaults.standard.set(data, forKey: dispatchKey)
        }
        if succeeded {
            // Flip to 已安装 immediately (host confirmation already arrived);
            // the host manifest may lag a few seconds behind.
            installed[bundleID] = InstalledApp(
                bundleIdentifier: bundleID,
                name: installed[bundleID]?.name ?? bundleID,
                version: version,
                build: build,
                folder: installed[bundleID]?.folder,
                origin: installed[bundleID]?.origin ?? .record
            )
            verifyInstalledInBackground(bundleID: bundleID)
        }
        refreshInstalled()
    }

    /// Polls the host installed list briefly after an install so the
    /// optimistic entry reconciles with the host's own record (version,
    /// build, folder) as soon as the host publishes it.
    private func verifyInstalledInBackground(bundleID: String) {
        Task { @MainActor in
            for delay in [2.0, 5.0, 10.0, 20.0] {
                try? await Task.sleep(for: .seconds(delay))
                refreshInstalled()
                if installed[bundleID]?.origin == .zContainer || installed[bundleID]?.origin == .liveContainer {
                    return
                }
            }
        }
    }

    // MARK: Persistence

    private var cacheRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let root = base.appending(path: "SourceCache", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func cacheURL(for id: UUID) -> URL {
        cacheRoot.appending(path: id.uuidString + ".json", directoryHint: .notDirectory)
    }

    private func writeCache(_ data: Data, for id: UUID) {
        try? data.write(to: cacheURL(for: id), options: [.atomic])
    }

    private func loadCachedPayloads() async {
        let snapshot = records
        let root = cacheRoot
        let parsed: [(UUID, AltSource)] = await Task.detached(priority: .userInitiated) {
            var out: [(UUID, AltSource)] = []
            for record in snapshot {
                let url = root.appending(path: record.id.uuidString + ".json", directoryHint: .notDirectory)
                guard let data = try? Data(contentsOf: url),
                      let source = try? SourceParser.parse(data, fallbackName: record.url?.host) else { continue }
                out.append((record.id, source))
            }
            return out
        }.value
        for (id, source) in parsed where payloads[id] == nil {
            payloads[id] = source
        }
    }

    private func saveRecords() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: recordsKey)
        }
    }

    private func loadRecords() {
        guard let data = UserDefaults.standard.data(forKey: recordsKey),
              let decoded = try? JSONDecoder().decode([SourceRecord].self, from: data) else { return }
        records = decoded
    }

    private func loadDispatchRecords() {
        guard let data = UserDefaults.standard.data(forKey: dispatchKey),
              let decoded = try? JSONDecoder().decode([String: DispatchRecord].self, from: data) else { return }
        dispatchRecords = decoded
    }
}
