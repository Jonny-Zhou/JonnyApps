import Foundation

/// Owns source records, fetched source payloads (disk cache with TTL),
/// installed-app state, and dispatch records.
@MainActor
final class SourceStore: ObservableObject {
    @Published private(set) var records: [SourceRecord] = [] { didSet { catalogDirty = true } }
    @Published private(set) var payloads: [UUID: AltSource] = [:] { didSet { catalogDirty = true } }
    @Published private(set) var refreshing: Set<UUID> = []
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

    init() {
        deviceUDID = UserDefaults.standard.string(forKey: udidKey) ?? ""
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

    private func rebuildCatalogIfNeeded() {
        guard catalogDirty else { return }
        catalogDirty = false
        var byBundle: [String: CatalogApp] = [:]
        byBundle.reserveCapacity(4096)
        for record in records where record.enabled {
            guard let source = payloads[record.id] else { continue }
            for app in source.apps where app.latest != nil {
                let entry = CatalogApp(app: app, sourceID: record.id, sourceName: source.name, sourceTint: source.tintColor)
                if let existing = byBundle[app.bundleIdentifier],
                   let newLatest = app.latest, let oldLatest = existing.app.latest {
                    // Prefer a downloadable entry over a locked one, then newer version.
                    let newScore = (newLatest.isDownloadable ? 1 : 0)
                    let oldScore = (oldLatest.isDownloadable ? 1 : 0)
                    if newScore > oldScore
                        || (newScore == oldScore && VersionCompare.compare(newLatest.version, oldLatest.version) == .orderedDescending) {
                        byBundle[app.bundleIdentifier] = entry
                    }
                } else if byBundle[app.bundleIdentifier] == nil {
                    byBundle[app.bundleIdentifier] = entry
                }
            }
        }
        cachedCatalog = byBundle.values.sorted { $0.app.name.localizedCompare($1.app.name) == .orderedAscending }
        var upd: [CatalogApp] = []
        var fresh: [CatalogApp] = []
        for entry in cachedCatalog {
            guard let latest = entry.latest, latest.isDownloadable,
                  let installedApp = installed[entry.app.bundleIdentifier],
                  let installedVersion = installedApp.version else { continue }
            if VersionCompare.isNewer(version: latest.version, build: latest.buildVersion, than: installedVersion, installedBuild: installedApp.build) {
                upd.append(entry)
            } else {
                fresh.append(entry)
            }
        }
        cachedUpdates = upd
        cachedUpToDate = fresh
    }

    func installState(for entry: CatalogApp, downloads: DownloadEngine) -> AppInstallState {
        if entry.locked { return .locked }
        if let latest = entry.latest,
           let job = downloads.job(forBundleID: entry.app.bundleIdentifier, version: latest.version) {
            switch job.state {
            case .downloading: return .downloading(progress: downloads.progress[job.id] ?? 0)
            case .queued, .paused: return .queued
            default: break
            }
        }
        guard let installedApp = installed[entry.app.bundleIdentifier] else { return .notInstalled }
        guard let latest = entry.latest, let installedVersion = installedApp.version else {
            return .installed
        }
        if VersionCompare.isNewer(version: latest.version, build: latest.buildVersion, than: installedVersion, installedBuild: installedApp.build) {
            return .updateAvailable(installedVersion: installedVersion)
        }
        return .installed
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
        defer { refreshing.remove(id) }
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
            }
            saveRecords()
        } catch {
            if let i = records.firstIndex(where: { $0.id == id }) {
                records[i].lastError = errorMessage(error)
            }
            saveRecords()
        }
    }

    /// One fetch with conditional validators + mirror fallback chain.
    /// Returns (data, etag, lastModified, notModified).
    private func fetchSourceData(url: URL, record: SourceRecord) async throws -> (Data?, String?, String?, Bool) {
        var lastError: Error = StoreError.badResponse
        for candidate in candidateURLs(for: url) {
            do {
                var request = URLRequest(url: candidate)
                request.timeoutInterval = candidate == url ? 20 : 15
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
                if candidate == url {
                    if let etag = record.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
                    if let modified = record.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
                }
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw StoreError.badResponse }
                if http.statusCode == 304 {
                    return (nil, record.etag, record.lastModified, true)
                }
                guard (200...299).contains(http.statusCode) else {
                    throw StoreError.http(http.statusCode)
                }
                return (data, http.value(forHTTPHeaderField: "ETag"), http.value(forHTTPHeaderField: "Last-Modified"), false)
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError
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
        refreshInstalled()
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
