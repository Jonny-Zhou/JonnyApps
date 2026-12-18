import Foundation

/// Owns source records, fetched source payloads (disk cache with TTL),
/// installed-app state, and dispatch records.
@MainActor
final class SourceStore: ObservableObject {
    @Published private(set) var records: [SourceRecord] = []
    @Published private(set) var payloads: [UUID: AltSource] = [:]
    @Published private(set) var refreshing: Set<UUID> = []
    @Published private(set) var installed: [String: InstalledApp] = [:]
    @Published var globalError: String?

    private(set) var dispatchRecords: [String: DispatchRecord] = [:]

    static let defaultSourceURL = "https://raw.githubusercontent.com/Jonny-Zhou/Source/release/apps.json"
    private let cacheTTL: TimeInterval = 6 * 60 * 60
    private let recordsKey = "sourcebox.records.v1"
    private let dispatchKey = "sourcebox.dispatch.v1"
    private let seededKey = "sourcebox.seeded.v1"

    init() {
        loadRecords()
        loadDispatchRecords()
        if !UserDefaults.standard.bool(forKey: seededKey) {
            UserDefaults.standard.set(true, forKey: seededKey)
            if records.isEmpty {
                addSource(urlString: Self.defaultSourceURL, refresh: false)
            }
        }
        loadCachedPayloads()
        refreshInstalled()
    }

    // MARK: Derived catalog

    var catalog: [CatalogApp] {
        var byBundle: [String: CatalogApp] = [:]
        for record in records where record.enabled {
            guard let source = payloads[record.id] else { continue }
            for app in source.apps where app.latest != nil {
                let entry = CatalogApp(app: app, sourceID: record.id, sourceName: source.name, sourceTint: source.tintColor)
                if let existing = byBundle[app.bundleIdentifier],
                   let newLatest = app.latest, let oldLatest = existing.app.latest {
                    if VersionCompare.compare(newLatest.version, oldLatest.version) == .orderedDescending {
                        byBundle[app.bundleIdentifier] = entry
                    }
                } else if byBundle[app.bundleIdentifier] == nil {
                    byBundle[app.bundleIdentifier] = entry
                }
            }
        }
        return byBundle.values.sorted { $0.app.name.localizedCompare($1.app.name) == .orderedAscending }
    }

    var updates: [CatalogApp] {
        catalog.filter { entry in
            guard let latest = entry.latest,
                  let installedApp = installed[entry.app.bundleIdentifier],
                  let installedVersion = installedApp.version else { return false }
            return VersionCompare.isNewer(
                version: latest.version,
                build: latest.buildVersion,
                than: installedVersion,
                installedBuild: installedApp.build
            )
        }
    }

    var upToDate: [CatalogApp] {
        catalog.filter { entry in
            guard let latest = entry.latest,
                  let installedApp = installed[entry.app.bundleIdentifier],
                  let installedVersion = installedApp.version else { return false }
            return !VersionCompare.isNewer(
                version: latest.version,
                build: latest.buildVersion,
                than: installedVersion,
                installedBuild: installedApp.build
            )
        }
    }

    func installState(for entry: CatalogApp, downloads: DownloadEngine) -> AppInstallState {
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

    func addSource(urlString: String, refresh: Bool = true) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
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
            let source = try JSONDecoder().decode(AltSource.self, from: data)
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

    func refreshSource(_ id: UUID, force: Bool) async {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[idx]
        guard record.enabled, !record.isLocalFile, let url = record.url else { return }
        if !force, let last = record.lastFetchedAt, Date().timeIntervalSince(last) < cacheTTL, payloads[id] != nil {
            return
        }
        if refreshing.contains(id) { return }
        refreshing.insert(id)
        defer { refreshing.remove(id) }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw StoreError.badResponse
            }
            guard http.statusCode == 200 else {
                throw StoreError.http(http.statusCode)
            }
            let source = try JSONDecoder().decode(AltSource.self, from: data)
            payloads[id] = source
            writeCache(data, for: id)
            if let i = records.firstIndex(where: { $0.id == id }) {
                records[i].lastFetchedAt = Date()
                records[i].lastError = nil
            }
            saveRecords()
        } catch {
            if let i = records.firstIndex(where: { $0.id == id }) {
                records[i].lastError = errorMessage(error)
            }
            saveRecords()
        }
    }

    private func errorMessage(_ error: Error) -> String {
        if let storeError = error as? StoreError {
            return storeError.message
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

    private func loadCachedPayloads() {
        for record in records {
            guard let data = try? Data(contentsOf: cacheURL(for: record.id)),
                  let source = try? JSONDecoder().decode(AltSource.self, from: data) else { continue }
            payloads[record.id] = source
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
