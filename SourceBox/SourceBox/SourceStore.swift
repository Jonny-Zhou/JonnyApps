import Foundation

/// Download-task wrapper reporting progress; used for source fetches so
/// multi-MB store payloads transfer in bulk with a visible progress value.
private final class SourceDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var onProgress: ((Double) -> Void)?
    private var lastPublished = -1.0

    func download(request: URLRequest, session: URLSession, onProgress: @escaping (Double) -> Void) async throws -> (URL, URLResponse) {
        self.onProgress = onProgress
        // Cancellation must reach the URLSession task, otherwise a refresh
        // timeout cannot actually stop a stalled transfer.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let task = session.downloadTask(with: request)
                self.task = task
                task.delegate = self
                task.resume()
            }
        } onCancel: {
            task?.cancel()
        }
    }

    private var task: URLSessionDownloadTask?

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

/// Display metadata for one source, persisted separately from the catalog
/// payload: cards show the real name/icon/count immediately on relaunch,
/// and a damaged payload cache never degrades the list to raw domains.
struct SourceMetadata: Codable, Sendable {
    var name: String
    var iconURL: String?
    var tintColor: String?
    var appCount: Int
    var lockedCount: Int
    var isStore: Bool
    var updatedAt: Date

    init(source: AltSource) {
        name = source.name
        iconURL = source.iconURL
        tintColor = source.tintColor
        appCount = source.apps.count
        lockedCount = source.lockedCount
        isStore = source.isStore
        updatedAt = Date()
    }
}

/// Outcome of adding one source link (bulk import reports these per link).
enum SourceImportOutcome: Equatable {
    case added
    case existing
    case invalid(String)

    var label: String {
        switch self {
        case .added: return "已添加"
        case .existing: return "已存在，已跳过"
        case .invalid(let reason): return "无效：\(reason)"
        }
    }
}

struct SourceImportResult: Identifiable {
    var id = UUID()
    var link: String
    var outcome: SourceImportOutcome
}

/// Extracts every http(s) link from free-form pasted text: one-per-line
/// lists, markdown, or links embedded in prose with CJK punctuation.
/// Results are normalized (GitHub blob → raw) and deduped.
enum SourceLinkExtractor {
    static func extract(_ text: String) -> [String] {
        let pattern = #"https?://[^\s<>"'`，。；：！？、【】「」『』《》]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsText = text as NSString
        var seen: Set<String> = []
        var links: [String] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            var candidate = nsText.substring(with: match.range)
            // Trim trailing punctuation that prose/markdown glues on.
            let trailing = CharacterSet(charactersIn: ".,;:!?)]}>")
            while let last = candidate.unicodeScalars.last, trailing.contains(last) {
                candidate.removeLast()
            }
            let normalized = SourceStore.normalizedSourceURLString(candidate)
            guard let url = URL(string: normalized),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  url.host != nil else { continue }
            if seen.insert(normalized).inserted {
                links.append(normalized)
            }
        }
        return links
    }
}

/// Crash-safe JSON file persistence: write to a temp file in the same
/// directory, rotate the previous good file to a .bak sibling, then
/// rename over the main file. Loads validate and fall back to the .bak
/// (last-good) copy, so a crash mid-write can never corrupt state.
enum StateFiles {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let root = base.appending(path: "SourceBoxState", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func file(_ name: String) -> URL {
        root.appending(path: name, directoryHint: .notDirectory)
    }

    private static func backup(_ name: String) -> URL {
        root.appending(path: name + ".bak", directoryHint: .notDirectory)
    }

    static func write(_ data: Data, to name: String) {
        let fm = FileManager.default
        let main = file(name)
        let temp = root.appending(path: name + ".tmp-" + UUID().uuidString, directoryHint: .notDirectory)
        do {
            try data.write(to: temp, options: [])
            if let handle = try? FileHandle(forWritingTo: temp) {
                try? handle.synchronize()
                try? handle.close()
            }
            if fm.fileExists(atPath: main.path) {
                let bak = backup(name)
                try? fm.removeItem(at: bak)
                try? fm.copyItem(at: main, to: bak)
                _ = try fm.replaceItemAt(main, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: main)
            }
        } catch {
            try? fm.removeItem(at: temp)
        }
    }

    /// Main file first, then last-good backup; each candidate must pass
    /// the caller's validation before it is accepted.
    static func load(_ name: String, validate: (Data) -> Bool) -> Data? {
        for candidate in [file(name), backup(name)] {
            if let data = try? Data(contentsOf: candidate), !data.isEmpty, validate(data) {
                return data
            }
        }
        return nil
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
    /// Persisted per-source display metadata (name/icon/count), kept apart
    /// from catalog payloads so cards render correctly on relaunch even
    /// before payloads finish loading or if a payload cache is damaged.
    @Published private(set) var metadata: [UUID: SourceMetadata] = [:]
    private var refreshStartedAt: [UUID: Date] = [:]
    private var watchdogTask: Task<Void, Never>?
    private var cacheLoadTask: Task<Void, Never>?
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
    // view access was the main jank source with big sources. Rebuilds run
    // off the main thread and publish precomputed indexes (default + newest
    // order, per-source lists), so sort switches are instant array swaps
    // and the first frame after resume renders the previous cache instead
    // of blocking on a rebuild.
    private var catalogDirty = true
    private var cachedCatalog: [CatalogApp] = []
    private var cachedCatalogNewest: [CatalogApp] = []
    private var cachedUpdates: [CatalogApp] = []
    private var cachedUpToDate: [CatalogApp] = []
    private var cachedIgnored: [CatalogApp] = []
    private var cachedSourceEntries: [UUID: SourceEntryPair] = [:]
    private var rebuildTask: Task<Void, Never>?
    private var rebuildGeneration = 0
    /// Bumped every time a rebuilt catalog is published; views key their
    /// filtering tasks on it.
    @Published private(set) var catalogGeneration = 0
    /// True while an off-main rebuild is in flight (subtle progress only).
    @Published private(set) var catalogUpdating = false

    struct SourceEntryPair: Sendable {
        var defaultOrder: [CatalogApp]
        var newest: [CatalogApp]
    }

    /// Update-ignore state: whole apps (by group key) and single versions.
    @Published private(set) var ignoredAppKeys: Set<String> = [] { didSet { catalogDirty = true } }
    @Published private(set) var skippedVersions: [String: String] = [:] { didSet { catalogDirty = true } }
    private let ignoredAppsKey = "sourcebox.ignoredApps.v1"
    private let skippedVersionsKey = "sourcebox.skippedVersions.v1"

    /// Junk-filter visibility: hidden entries stay out of every list
    /// unless the user opts to show them (persisted).
    @Published var showFilteredEntries: Bool = false {
        didSet {
            UserDefaults.standard.set(showFilteredEntries, forKey: showFilteredKey)
            catalogDirty = true
            scheduleRebuildIfNeeded()
        }
    }
    private let showFilteredKey = "sourcebox.showFiltered.v1"
    /// Per-source hidden-entry counts from the last catalog rebuild.
    private var cachedFilteredCounts: [UUID: Int] = [:]

    /// Hidden junk entries in a source (0 before the first rebuild lands).
    func filteredCount(for record: SourceRecord) -> Int {
        scheduleRebuildIfNeeded()
        return cachedFilteredCounts[record.id] ?? 0
    }

    init() {
        deviceUDID = UserDefaults.standard.string(forKey: udidKey) ?? ""
        showFilteredEntries = UserDefaults.standard.bool(forKey: showFilteredKey)
        ignoredAppKeys = Set(UserDefaults.standard.stringArray(forKey: ignoredAppsKey) ?? [])
        skippedVersions = UserDefaults.standard.dictionary(forKey: skippedVersionsKey) as? [String: String] ?? [:]
        loadRecords()
        loadDispatchRecords()
        loadMetadata()
        if !UserDefaults.standard.bool(forKey: seededKey) {
            UserDefaults.standard.set(true, forKey: seededKey)
            if records.isEmpty {
                addSource(urlString: Self.defaultSourceURL, refresh: false)
            }
        }
        // Parse cached payloads off the main actor so a 10 MB store source
        // never blocks first frame. Refreshes await this load so they
        // never race it (the race made relaunch show raw domains with
        // stuck spinners while a full refetch crawled).
        cacheLoadTask = Task { await loadCachedPayloads() }
        startRefreshWatchdog()
        refreshInstalled()
    }

    // MARK: Derived catalog

    var catalog: [CatalogApp] {
        scheduleRebuildIfNeeded()
        return cachedCatalog
    }

    /// Precomputed newest-first catalog (instant sort swap, no sorting in views).
    var catalogNewest: [CatalogApp] {
        scheduleRebuildIfNeeded()
        return cachedCatalogNewest
    }

    /// Precomputed per-source entries in the requested order.
    func sourceEntries(_ sourceID: UUID, sort: CatalogSort) -> [CatalogApp] {
        scheduleRebuildIfNeeded()
        guard let pair = cachedSourceEntries[sourceID] else { return [] }
        return sort == .newest ? pair.newest : pair.defaultOrder
    }

    var updates: [CatalogApp] {
        scheduleRebuildIfNeeded()
        return cachedUpdates
    }

    var upToDate: [CatalogApp] {
        scheduleRebuildIfNeeded()
        return cachedUpToDate
    }

    /// Installed apps whose updates are ignored/skipped (for restore UI).
    var ignoredUpdates: [CatalogApp] {
        scheduleRebuildIfNeeded()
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

    /// Schedules an off-main catalog rebuild when inputs changed. Views
    /// keep rendering the previous cache meanwhile; the rebuilt indexes
    /// swap in atomically with a generation bump.
    private var rebuildScheduled = false

    private func scheduleRebuildIfNeeded() {
        // Called from view bodies via the catalog accessors: only flip a
        // plain flag synchronously; published state changes happen in the
        // deferred begin step, never during a view update.
        guard catalogDirty, !rebuildScheduled else { return }
        rebuildScheduled = true
        Task { @MainActor in
            self.beginRebuild()
        }
    }

    private func beginRebuild() {
        guard catalogDirty else {
            rebuildScheduled = false
            return
        }
        catalogDirty = false
        catalogUpdating = true
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let snapshot = CatalogSnapshot(
            records: records,
            payloads: payloads,
            installed: installed,
            ignoredAppKeys: ignoredAppKeys,
            skippedVersions: skippedVersions,
            showFiltered: showFilteredEntries
        )
        rebuildTask = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Self.computeCatalog(snapshot)
            }.value
            rebuildTask = nil
            rebuildScheduled = false
            catalogUpdating = false
            guard generation == rebuildGeneration else {
                scheduleRebuildIfNeeded()
                return
            }
            cachedCatalog = result.catalog
            cachedCatalogNewest = result.catalogNewest
            cachedUpdates = result.updates
            cachedUpToDate = result.upToDate
            cachedIgnored = result.ignored
            cachedSourceEntries = result.sourceEntries
            cachedFilteredCounts = result.filteredCounts
            catalogGeneration += 1
            if catalogDirty { scheduleRebuildIfNeeded() }
        }
    }

    private struct CatalogSnapshot: Sendable {
        var records: [SourceRecord]
        var payloads: [UUID: AltSource]
        var installed: [String: InstalledApp]
        var ignoredAppKeys: Set<String>
        var skippedVersions: [String: String]
        var showFiltered: Bool
    }

    private struct CatalogResult: Sendable {
        var catalog: [CatalogApp]
        var catalogNewest: [CatalogApp]
        var updates: [CatalogApp]
        var upToDate: [CatalogApp]
        var ignored: [CatalogApp]
        var sourceEntries: [UUID: SourceEntryPair]
        var filteredCounts: [UUID: Int]
    }

    /// Pure catalog computation (runs off the main thread): cross-source
    /// grouping, both sort orders, per-source grouped lists, update
    /// classification. All outputs are deduped by row ID so SwiftUI lists
    /// never see duplicate identities.
    private nonisolated static func computeCatalog(_ snapshot: CatalogSnapshot) -> CatalogResult {
        // Flatten every enabled source's apps in the user's source order,
        // judging junk per entry (ads, placeholders, dead listings,
        // duplicate spam), then group the same app across sources into
        // one entry (bundle ID when present; UDID-store apps by cleaned
        // name + major version, joining a bundle-ID group when name and
        // version line match). Hidden entries stay out unless the user
        // opted to show filtered entries.
        var entries: [CatalogApp] = []
        var perSource: [UUID: [CatalogApp]] = [:]
        var filteredCounts: [UUID: Int] = [:]
        var rank = 0
        for record in snapshot.records where record.enabled {
            defer { rank += 1 }
            guard let source = snapshot.payloads[record.id] else { continue }
            var sourceEntries: [CatalogApp] = []
            var hidden = 0
            var exactSeen: Set<String> = []
            var nameVersionCounts: [String: Int] = [:]
            for app in source.apps {
                var reason = JunkFilter.reason(for: app)
                if reason == nil, let latest = app.latest {
                    // Duplicate spam: identical listings repeated, or the
                    // same name+version flooded past three copies.
                    let exactKey = CatalogApp.normalizedName(app.name) + "|" + latest.version
                        + "|" + String(latest.size ?? -1) + "|" + (app.iconURL ?? "")
                    let floodKey = CatalogApp.normalizedName(app.name) + "|" + latest.version
                    nameVersionCounts[floodKey, default: 0] += 1
                    if !exactSeen.insert(exactKey).inserted || (nameVersionCounts[floodKey] ?? 0) > 3 {
                        reason = .duplicateSpam
                    }
                }
                if reason != nil { hidden += 1 }
                guard app.latest != nil else { continue }
                var entry = CatalogApp(app: app, sourceID: record.id, sourceName: source.name, sourceTint: source.tintColor)
                entry.sourceRank = rank
                entry.flatIndex = entries.count
                entry.junkReason = reason?.label
                if reason == nil || snapshot.showFiltered {
                    entries.append(entry)
                    sourceEntries.append(entry)
                }
            }
            filteredCounts[record.id] = hidden
            perSource[record.id] = sourceEntries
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
            guard var primary = primaryEntry(members) else { continue }
            primary.groupKey = key
            // Alternates follow the user's source order, newest first
            // within one source.
            primary.alternates = members
                .filter { $0.id != primary.id }
                .sorted {
                    if $0.sourceRank != $1.sourceRank { return $0.sourceRank < $1.sourceRank }
                    let byVersion = VersionCompare.compare($0.latest?.version ?? "", $1.latest?.version ?? "")
                    if byVersion != .orderedSame { return byVersion == .orderedDescending }
                    return $0.flatIndex < $1.flatIndex
                }
            primaries.append(primary)
        }
        // Default aggregation order follows the user's source order:
        // primary's source first, then its place inside that source.
        let catalog = dedupedByID(primaries.sorted {
            if $0.sourceRank != $1.sourceRank { return $0.sourceRank < $1.sourceRank }
            if $0.flatIndex != $1.flatIndex { return $0.flatIndex < $1.flatIndex }
            let byName = $0.app.name.localizedCompare($1.app.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return $0.id < $1.id
        })
        let catalogNewest = dedupedByID(CatalogSort.newest.sorted(catalog))
        var upd: [CatalogApp] = []
        var fresh: [CatalogApp] = []
        var ignored: [CatalogApp] = []
        for entry in catalog {
            guard let installedApp = entry.groupMembers.compactMap({ snapshot.installed[$0.app.bundleIdentifier] }).first,
                  let installedVersion = installedApp.version else { continue }
            if snapshot.ignoredAppKeys.contains(entry.groupKey) {
                ignored.append(entry)
                continue
            }
            guard let best = entry.bestDownloadableVersion else {
                fresh.append(entry)
                continue
            }
            if VersionCompare.isNewer(version: best.version, build: best.buildVersion, than: installedVersion, installedBuild: installedApp.build) {
                if snapshot.skippedVersions[entry.groupKey] == best.version {
                    ignored.append(entry)
                } else {
                    upd.append(entry)
                }
            } else {
                fresh.append(entry)
            }
        }
        var sourcePairs: [UUID: SourceEntryPair] = [:]
        for (sourceID, sourceEntries) in perSource {
            let grouped = dedupedByID(groupedWithinSource(sourceEntries))
            sourcePairs[sourceID] = SourceEntryPair(
                defaultOrder: grouped,
                newest: dedupedByID(CatalogSort.newest.sorted(grouped))
            )
        }
        return CatalogResult(
            catalog: catalog,
            catalogNewest: catalogNewest,
            updates: upd,
            upToDate: fresh,
            ignored: ignored,
            sourceEntries: sourcePairs,
            filteredCounts: filteredCounts
        )
    }

    private nonisolated static func primaryEntry(_ members: [CatalogApp]) -> CatalogApp? {
        members.max { a, b in
            let sa = CatalogApp.entryScore(a), sb = CatalogApp.entryScore(b)
            if sa.0 != sb.0 { return sa.0 < sb.0 }
            if sa.1 != sb.1 { return sa.1 < sb.1 }
            let byVersion = VersionCompare.compare(sa.2, sb.2)
            if byVersion != .orderedSame { return byVersion == .orderedAscending }
            // Equal scores: the earlier source in the user's order wins.
            if a.sourceRank != b.sourceRank { return a.sourceRank > b.sourceRank }
            return a.flatIndex > b.flatIndex
        }
    }

    /// Merges same-app duplicates inside one source into a single row,
    /// preserving first-appearance (source) order.
    private nonisolated static func groupedWithinSource(_ entries: [CatalogApp]) -> [CatalogApp] {
        var groups: [String: [CatalogApp]] = [:]
        var order: [String] = []
        for entry in entries {
            let key = entry.app.isStoreApp
                ? "name:" + CatalogApp.normalizedName(entry.app.name) + "|" + CatalogApp.majorVersion(entry.latest?.version)
                : "bid:" + entry.app.bundleIdentifier
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        return order.compactMap { key in
            guard let members = groups[key], var primary = primaryEntry(members) else { return nil }
            primary.groupKey = key
            primary.alternates = members.filter { $0.id != primary.id }
            return primary
        }
    }

    /// Drops later rows whose SwiftUI identity repeats an earlier one.
    private nonisolated static func dedupedByID(_ entries: [CatalogApp]) -> [CatalogApp] {
        var seen: Set<String> = []
        seen.reserveCapacity(entries.count)
        return entries.filter { seen.insert($0.id).inserted }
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
    nonisolated static func normalizedSourceURLString(_ raw: String) -> String {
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

    @discardableResult
    func addSource(urlString: String, refresh: Bool = true, reportError: Bool = true) -> SourceImportOutcome {
        let trimmed = Self.normalizedSourceURLString(urlString)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
            if reportError { globalError = "源地址无效，请输入 http(s) 链接" }
            return .invalid("不是有效的 http(s) 链接")
        }
        if records.contains(where: { $0.urlString == trimmed }) {
            if reportError { globalError = "这个源已经添加过了" }
            return .existing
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
        return .added
    }

    /// Bulk import: extracts every http(s) link from pasted text (links
    /// may be one-per-line or embedded in prose), dedupes, skips sources
    /// already present, adds the rest in one go, and returns a per-link
    /// result summary. Refresh runs once for the whole batch.
    func addSources(fromText text: String) -> [SourceImportResult] {
        let links = SourceLinkExtractor.extract(text)
        var results: [SourceImportResult] = []
        var addedAny = false
        for link in links {
            let outcome = addSource(urlString: link, refresh: false, reportError: false)
            if outcome == .added { addedAny = true }
            results.append(SourceImportResult(link: link, outcome: outcome))
        }
        if addedAny {
            Task { await refreshAll(force: false) }
        }
        return results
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
            updateMetadata(for: record.id, source: source)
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
        metadata[record.id] = nil
        saveMetadata()
        try? FileManager.default.removeItem(at: cacheURL(for: record.id))
        try? FileManager.default.removeItem(at: cacheBackupURL(for: record.id))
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

    /// Commits a drag-reordered source order (edit mode saves on exit).
    /// Records missing from `ids` (added mid-edit) keep their relative
    /// order at the end. The new order persists and drives catalog
    /// aggregation ordering via the rebuild `records` triggers.
    func applySourceOrder(_ ids: [UUID]) {
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var ordered = ids.compactMap { byID[$0] }
        let placed = Set(ordered.map { $0.id })
        ordered += records.filter { !placed.contains($0.id) }
        guard ordered.map({ $0.id }) != records.map({ $0.id }) else { return }
        records = ordered
        saveRecords()
    }

    func sourceName(for record: SourceRecord) -> String {
        payloads[record.id]?.name ?? metadata[record.id]?.name ?? record.url?.host ?? record.urlString
    }

    /// App count for cards: live payload first, persisted metadata next,
    /// so counts never vanish while payloads reload. Hidden junk entries
    /// don't count (the card notes how many were filtered separately).
    func appCount(for record: SourceRecord) -> Int? {
        guard let total = payloads[record.id]?.apps.count ?? metadata[record.id]?.appCount else {
            return nil
        }
        return max(0, total - (cachedFilteredCounts[record.id] ?? 0))
    }

    func sourceIconURL(for record: SourceRecord) -> String? {
        payloads[record.id]?.iconURL ?? metadata[record.id]?.iconURL
    }

    func sourceTint(for record: SourceRecord) -> String? {
        payloads[record.id]?.tintColor ?? metadata[record.id]?.tintColor
    }

    func lockedCount(for record: SourceRecord) -> Int {
        payloads[record.id]?.lockedCount ?? metadata[record.id]?.lockedCount ?? 0
    }

    func isStoreSource(_ record: SourceRecord) -> Bool {
        record.isStore || (payloads[record.id]?.isStore ?? false) || (metadata[record.id]?.isStore ?? false)
    }

    /// Records display metadata from a parsed payload and persists it.
    private func updateMetadata(for id: UUID, source: AltSource) {
        metadata[id] = SourceMetadata(source: source)
        saveMetadata()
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
        // Never race the initial cache load: deciding "no payload, must
        // fetch" before cached payloads land caused the post-crash
        // raw-domain + stuck-spinner state.
        await cacheLoadTask?.value
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[idx]
        guard record.enabled, !record.isLocalFile, let url = fetchURL(for: record) else { return }
        if !force, let last = record.lastFetchedAt, Date().timeIntervalSince(last) < cacheTTL, payloads[id] != nil {
            return
        }
        if refreshing.contains(id) { return }
        refreshing.insert(id)
        refreshStartedAt[id] = Date()
        defer {
            refreshing.remove(id)
            refreshProgress[id] = nil
            refreshStartedAt[id] = nil
        }
        do {
            let (data, etag, lastModified, notModified) = try await withRefreshTimeout(record: record) {
                try await self.fetchSourceData(url: url, record: record)
            }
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
            updateMetadata(for: id, source: source)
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

    /// Overall refresh deadline: mirror retries against a stalling server
    /// used to keep the spinner alive for many minutes. The deadline caps
    /// the whole attempt chain; the watchdog below is the backstop.
    private func refreshDeadline(for record: SourceRecord) -> TimeInterval {
        (record.isStore || (record.lastBytes ?? 0) > 2_000_000) ? 180 : 60
    }

    private func withRefreshTimeout<T: Sendable>(
        record: SourceRecord,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let deadline = refreshDeadline(for: record)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(deadline))
                throw StoreError.timeout
            }
            guard let result = try await group.next() else { throw StoreError.badResponse }
            group.cancelAll()
            return result
        }
    }

    /// Backstop for any refresh that somehow outlives its deadline
    /// (leaked continuation, wedged parse): force-clear the spinner state
    /// and surface a timeout error instead of spinning forever.
    private func startRefreshWatchdog() {
        watchdogTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                let now = Date()
                let expired = refreshStartedAt.filter { id, started in
                    guard let record = records.first(where: { $0.id == id }) else { return false }
                    return now.timeIntervalSince(started) > refreshDeadline(for: record) + 30
                }.map { $0.key }
                for id in expired {
                    refreshing.remove(id)
                    refreshProgress[id] = nil
                    refreshStartedAt[id] = nil
                    if let i = records.firstIndex(where: { $0.id == id }) {
                        records[i].lastError = StoreError.timeout.message
                    }
                }
                if !expired.isEmpty { saveRecords() }
            }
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
            try Task.checkCancellation()
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(attempt == 1 ? 2 : 5))
            }
            for candidate in candidateURLs(for: url) {
                try Task.checkCancellation()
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
        case timeout

        var message: String {
            switch self {
            case .badResponse: return "源服务器无响应"
            case .http(let code): return "源服务器返回 \(code)"
            case .timeout: return "刷新超时，请稍后重试"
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
        saveDispatchRecords()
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

    private func cacheBackupURL(for id: UUID) -> URL {
        cacheRoot.appending(path: id.uuidString + ".json.bak", directoryHint: .notDirectory)
    }

    /// Rotates the previous cache to .bak, then atomically replaces it.
    /// Only called with data that already parsed successfully.
    private func writeCache(_ data: Data, for id: UUID) {
        let fm = FileManager.default
        let main = cacheURL(for: id)
        if fm.fileExists(atPath: main.path) {
            try? fm.removeItem(at: cacheBackupURL(for: id))
            try? fm.copyItem(at: main, to: cacheBackupURL(for: id))
        }
        try? data.write(to: main, options: [.atomic])
    }

    private func loadCachedPayloads() async {
        let snapshot = records
        let root = cacheRoot
        let parsed: [(UUID, AltSource)] = await Task.detached(priority: .userInitiated) {
            var out: [(UUID, AltSource)] = []
            for record in snapshot {
                let main = root.appending(path: record.id.uuidString + ".json", directoryHint: .notDirectory)
                let backup = root.appending(path: record.id.uuidString + ".json.bak", directoryHint: .notDirectory)
                var source: AltSource?
                if let data = try? Data(contentsOf: main) {
                    source = try? SourceParser.parse(data, fallbackName: record.url?.host)
                }
                if source == nil, let data = try? Data(contentsOf: backup),
                   let recovered = try? SourceParser.parse(data, fallbackName: record.url?.host) {
                    // Main cache damaged (e.g. crash mid-write in an older
                    // build): restore the last-good copy.
                    source = recovered
                    try? data.write(to: main, options: [.atomic])
                }
                if let source { out.append((record.id, source)) }
            }
            return out
        }.value
        var repairedMetadata = false
        for (id, source) in parsed where payloads[id] == nil {
            payloads[id] = source
            // Migration/repair: rebuild display metadata from cached
            // payloads when it is missing or stale.
            if metadata[id] == nil || metadata[id]?.appCount != source.apps.count {
                metadata[id] = SourceMetadata(source: source)
                repairedMetadata = true
            }
        }
        if repairedMetadata { saveMetadata() }
    }

    // MARK: Records / dispatch / metadata persistence
    //
    // File-backed with temp+rename writes and last-good backups
    // (StateFiles). Legacy UserDefaults copies are read once as a
    // migration fallback and kept updated as a secondary mirror.

    private func saveRecords() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        StateFiles.write(data, to: "records.json")
        UserDefaults.standard.set(data, forKey: recordsKey)
    }

    private func loadRecords() {
        let validate: (Data) -> Bool = { data in
            (try? JSONDecoder().decode([SourceRecord].self, from: data)) != nil
        }
        var decoded: [SourceRecord]?
        if let data = StateFiles.load("records.json", validate: validate) {
            decoded = try? JSONDecoder().decode([SourceRecord].self, from: data)
        }
        if decoded == nil, let legacy = UserDefaults.standard.data(forKey: recordsKey) {
            decoded = try? JSONDecoder().decode([SourceRecord].self, from: legacy)
        }
        guard let decoded else { return }
        // Repair pass: drop unusable entries, dedupe IDs.
        var seen: Set<UUID> = []
        records = decoded.filter { record in
            guard seen.insert(record.id).inserted else { return false }
            if record.isLocalFile { return true }
            guard let url = record.url, url.scheme == "https" || url.scheme == "http" else { return false }
            return true
        }
        // Persist the repaired/migrated state in the new format.
        saveRecords()
    }

    private func saveDispatchRecords() {
        guard let data = try? JSONEncoder().encode(dispatchRecords) else { return }
        StateFiles.write(data, to: "dispatch.json")
        UserDefaults.standard.set(data, forKey: dispatchKey)
    }

    private func loadDispatchRecords() {
        let validate: (Data) -> Bool = { data in
            (try? JSONDecoder().decode([String: DispatchRecord].self, from: data)) != nil
        }
        if let data = StateFiles.load("dispatch.json", validate: validate),
           let decoded = try? JSONDecoder().decode([String: DispatchRecord].self, from: data) {
            dispatchRecords = decoded
            return
        }
        if let legacy = UserDefaults.standard.data(forKey: dispatchKey),
           let decoded = try? JSONDecoder().decode([String: DispatchRecord].self, from: legacy) {
            dispatchRecords = decoded
            saveDispatchRecords()
        }
    }

    private func saveMetadata() {
        let encodable = Dictionary(uniqueKeysWithValues: metadata.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(encodable) else { return }
        StateFiles.write(data, to: "metadata.json")
    }

    private func loadMetadata() {
        let validate: (Data) -> Bool = { data in
            (try? JSONDecoder().decode([String: SourceMetadata].self, from: data)) != nil
        }
        guard let data = StateFiles.load("metadata.json", validate: validate),
              let decoded = try? JSONDecoder().decode([String: SourceMetadata].self, from: data) else { return }
        metadata = Dictionary(decoded.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        }, uniquingKeysWith: { _, new in new })
    }
}
