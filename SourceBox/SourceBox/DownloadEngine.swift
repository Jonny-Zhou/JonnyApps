import Foundation
import UIKit

enum DownloadState: String, Codable, Sendable {
    case queued
    case downloading
    case paused
    case failed
    case completed
}

enum DispatchState: String, Codable, Sendable {
    case notDispatched
    case dispatching
    case waitingResult
    case succeeded
    case failed
}

struct DownloadJob: Codable, Identifiable, Sendable {
    var id: UUID
    var bundleIdentifier: String
    var appName: String
    var version: String
    var build: String?
    var urlString: String
    var totalBytes: Int64
    var state: DownloadState
    var errorMessage: String?
    var dispatchState: DispatchState
    var dispatchMessage: String?
    var zeusRequestID: UUID?
    var createdAt: Date
    var finishedAt: Date?
    /// Index into the mirror candidate list chosen by the speed probe.
    var candidateIndex: Int?
    /// Validators captured at plan time; resume reuses persisted
    /// slices only while these still match the server file.
    var etag: String?
    var lastModified: String?
    /// Consecutive segment failures on the current candidate.
    /// Mirror rotation requires a sustained streak (>= 2), never a
    /// single hiccup — per-retry rotation flapped between hosts and
    /// made speeds swing wildly.
    var candidateFailStreak: Int?
    /// True for jobs created from a pasted/shared link (no catalog entry).
    /// Their placeholder identity is replaced by the IPA's real bundle ID,
    /// name, and version after download. Optional so jobs saved by older
    /// builds still decode.
    var isLinkDownload: Bool?
    /// True when the job updates SourceBox itself. Self-updates never
    /// replace in-process: the downloaded IPA is handed to the zContainer
    /// host (Zeus silent + terminateRunning + relaunch), which terminates
    /// this guest, swaps the bundle, and relaunches the box. Optional so
    /// jobs saved by older builds still decode.
    var isSelfUpdate: Bool?
    /// Catalog artwork for the download card (link jobs fill this
    /// from the IPA after completion when possible).
    var iconURL: String?

    var url: URL? { URL(string: urlString) }

    var selfUpdate: Bool { isSelfUpdate == true || bundleIdentifier == SelfUpdate.bundleID }
}

/// SourceBox's own identity, for self-update detection and reconciliation.
enum SelfUpdate {
    static var bundleID: String { Bundle.main.bundleIdentifier ?? "com.jonny.sourcebox" }
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }
    static var currentBuild: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    /// Whether the running build already is the job's target version.
    static func isCurrent(version: String, build: String?) -> Bool {
        guard VersionCompare.compare(version, currentVersion) == .orderedSame else { return false }
        guard let build, let currentBuild else { return true }
        return build == currentBuild
    }
}

struct SegmentState: Codable, Sendable {
    var start: Int64
    var end: Int64 // inclusive; -1 when unknown (single stream)
    var written: Int64
    /// A cancel(byProducingResumeData:) blob is on disk for this
    /// segment: resume continues mid-segment instead of restarting
    /// it (plain cancel discards the system's temp file, which is
    /// why pause used to restart from zero).
    var hasResumeData: Bool? = nil

    var length: Int64 { end >= start ? end - start + 1 : 0 }
    var isComplete: Bool { end >= start && written >= length }
}

/// Pure resume planning: which byte ranges still need fetching.
/// Kept free of engine state so it is unit-testable (pause at 30%
/// must request only the missing 70%).
enum ResumePlanner {
    struct MissingRange: Equatable {
        var segment: Int
        var from: Int64
        var to: Int64 // inclusive; -1 = open-ended
    }

    static func missingRanges(segments: [SegmentState]) -> [MissingRange] {
        segments.enumerated().compactMap { index, segment in
            guard !segment.isComplete else { return nil }
            let from = segment.start + segment.written
            if segment.end >= 0, from > segment.end { return nil }
            return MissingRange(segment: index, from: from, to: segment.end)
        }
    }

    /// Whether persisted progress may be reused: only when the
    /// server file still matches the validators captured at plan
    /// time. A changed file (new ETag/Last-Modified/length) forces
    /// a clean restart instead of splicing two different files.
    static func canReuse(
        plannedLength: Int64, plannedETag: String?, plannedModified: String?,
        currentLength: Int64, currentETag: String?, currentModified: String?
    ) -> Bool {
        if plannedLength > 0, currentLength > 0, plannedLength != currentLength { return false }
        if let plannedETag, let currentETag, plannedETag != currentETag { return false }
        if let plannedModified, let currentModified, plannedModified != currentModified { return false }
        return true
    }
}

/// Segmented background downloader.
///
/// - Transfers run as download tasks on a background URLSession, so they
///   survive backgrounding and termination; on relaunch live tasks are
///   reattached via taskDescription and unfinished jobs auto-resume.
/// - Large files split into up to 8 range segments (~8 MB each); segment
///   state persists on disk and reconciles with part-file sizes, so resume
///   after a kill or network change continues from the byte offset.
/// - GitHub-hosted IPAs get a mirror candidate chain; a concurrent HEAD
///   probe picks the fastest range-capable host, and segment failures
///   rotate to the next candidate with backoff before giving up.
@MainActor
final class DownloadEngine: NSObject, ObservableObject {
    @Published private(set) var jobs: [DownloadJob] = []
    @Published private(set) var progress: [UUID: Double] = [:]
    @Published private(set) var speeds: [UUID: Double] = [:]

    var onJobCompleted: ((DownloadJob) -> Void)?

    /// Set by the app delegate for background-session relaunch events.
    static var backgroundCompletionHandler: (() -> Void)?

    private let maxConcurrentJobs = 2
    private var session: URLSession!
    private var segments: [UUID: [SegmentState]] = [:]
    private var tasks: [Int: TaskInfo] = [:]
    private var segmentRetries: [String: Int] = [:]
    private var speedSamples: [UUID: (bytes: Int64, time: Date)] = [:]
    private var lastProgressPublish: [UUID: Date] = [:]
    private var lastSegmentSave: [UUID: Date] = [:]
    private var activeJobIDs: Set<UUID> = []

    private struct TaskInfo {
        var jobID: UUID
        var segment: Int
        var baseWritten: Int64
        var rangeRequested: Bool
        /// Last totalBytesWritten reported for this task (pause
        /// accounting: segment written = base + this, clamped).
        var lastTaskBytes: Int64 = 0
        var lastTaskExpected: Int64 = -1
        /// Started from resume data: the finished temp file holds
        /// the segment's full bytes, not just the remainder.
        var fromResumeData: Bool = false
    }

    /// Live task objects by taskIdentifier (pause needs them to
    /// produce resume data instead of discarding partial bytes).
    private var taskObjects: [Int: URLSessionDownloadTask] = [:]
    /// Adaptive segment concurrency per job: ramps up while bytes
    /// flow, backs off when the aggregate stalls.
    private var segmentCaps: [UUID: Int] = [:]
    private var lastByteGrowth: [UUID: (bytes: Int64, time: Date)] = [:]
    private var capRampAt: [UUID: Date] = [:]

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "com.jonny.sourcebox.downloads")
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 3600
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.shouldUseExtendedBackgroundIdleMode = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        loadJobs()
        reattachBackgroundTasks()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                for jobID in self.segments.keys { self.saveSegments(jobID) }
                self.saveJobs()
            }
        }
    }

    // MARK: Paths

    private var downloadsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let root = base.appending(path: "Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func jobDirectory(_ id: UUID) -> URL {
        downloadsRoot.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    func finalFileURL(_ job: DownloadJob) -> URL {
        jobDirectory(job.id).appending(path: "app.ipa", directoryHint: .notDirectory)
    }

    private func partURL(_ jobID: UUID, _ index: Int) -> URL {
        jobDirectory(jobID).appending(path: "part-\(index)", directoryHint: .notDirectory)
    }

    private func partSize(_ jobID: UUID, _ index: Int) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: partURL(jobID, index).path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func resumeDataURL(_ jobID: UUID, _ index: Int) -> URL {
        jobDirectory(jobID).appending(path: "resume-\(index).data", directoryHint: .notDirectory)
    }

    private var jobsFile: URL {
        downloadsRoot.appending(path: "jobs.json", directoryHint: .notDirectory)
    }

    // MARK: Queue API

    func enqueue(app: CatalogApp, version: AltVersion) {
        // One record per app+version: an active job absorbs the tap, a
        // completed job re-dispatches instead of downloading again (this
        // used to stack duplicate rows: one 已安装, one 发送失败).
        let siblings = jobs.filter { $0.bundleIdentifier == app.app.bundleIdentifier && $0.version == version.version }
        if siblings.contains(where: { $0.state == .downloading || $0.state == .queued || $0.state == .paused }) {
            return
        }
        if let done = siblings.first(where: { $0.state == .completed }) {
            removeSiblings(of: done)
            if done.dispatchState == .succeeded {
                return
            }
            onJobCompleted?(done)
            return
        }
        for stale in siblings where stale.state == .failed {
            try? FileManager.default.removeItem(at: jobDirectory(stale.id))
            jobs.removeAll { $0.id == stale.id }
        }
        let job = DownloadJob(
            id: UUID(),
            bundleIdentifier: app.app.bundleIdentifier,
            appName: app.app.name,
            version: version.version,
            build: version.buildVersion,
            urlString: version.downloadURL,
            totalBytes: version.size ?? 0,
            state: .queued,
            errorMessage: nil,
            dispatchState: .notDispatched,
            dispatchMessage: nil,
            zeusRequestID: nil,
            createdAt: Date(),
            finishedAt: nil,
            candidateIndex: nil,
            isLinkDownload: false,
            isSelfUpdate: app.app.bundleIdentifier == SelfUpdate.bundleID,
            iconURL: app.app.iconURL
        )
        jobs.insert(job, at: 0)
        try? FileManager.default.createDirectory(at: jobDirectory(job.id), withIntermediateDirectories: true)
        saveJobs()
        pumpQueue()
    }

    /// Enqueues a download from a pasted/shared IPA link. Identity starts
    /// as a URL-derived placeholder and is replaced by the IPA's real
    /// bundle ID/name/version once the file lands (see finalize).
    func enqueueLink(url: URL, name: String, version: String?) {
        let bundleID = LinkDownloadParser.syntheticID(for: url)
        let siblings = jobs.filter { $0.bundleIdentifier == bundleID || $0.urlString == url.absoluteString }
        if siblings.contains(where: { $0.state == .downloading || $0.state == .queued || $0.state == .paused }) {
            return
        }
        if let done = siblings.first(where: { $0.state == .completed }) {
            if done.dispatchState == .succeeded { return }
            onJobCompleted?(done)
            return
        }
        for stale in siblings where stale.state == .failed {
            try? FileManager.default.removeItem(at: jobDirectory(stale.id))
            jobs.removeAll { $0.id == stale.id }
        }
        let job = DownloadJob(
            id: UUID(),
            bundleIdentifier: bundleID,
            appName: name,
            version: version ?? "未知版本",
            build: nil,
            urlString: url.absoluteString,
            totalBytes: 0,
            state: .queued,
            errorMessage: nil,
            dispatchState: .notDispatched,
            dispatchMessage: nil,
            zeusRequestID: nil,
            createdAt: Date(),
            finishedAt: nil,
            candidateIndex: nil,
            isLinkDownload: true,
            isSelfUpdate: false
        )
        jobs.insert(job, at: 0)
        try? FileManager.default.createDirectory(at: jobDirectory(job.id), withIntermediateDirectories: true)
        saveJobs()
        pumpQueue()
    }

    /// Imports an IPA file handed to SourceBox (Files share / open-in):
    /// copies it in as an already-completed link job and dispatches.
    func enqueueLocalFile(_ fileURL: URL) {
        let accessing = fileURL.startAccessingSecurityScopedResource()
        defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }
        let job = DownloadJob(
            id: UUID(),
            bundleIdentifier: LinkDownloadParser.syntheticID(for: fileURL),
            appName: fileURL.deletingPathExtension().lastPathComponent,
            version: "未知版本",
            build: nil,
            urlString: fileURL.absoluteString,
            totalBytes: 0,
            state: .queued,
            errorMessage: nil,
            dispatchState: .notDispatched,
            dispatchMessage: nil,
            zeusRequestID: nil,
            createdAt: Date(),
            finishedAt: nil,
            candidateIndex: nil,
            isLinkDownload: true,
            isSelfUpdate: false
        )
        jobs.insert(job, at: 0)
        let directory = jobDirectory(job.id)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try FileManager.default.copyItem(at: fileURL, to: finalFileURL(job))
        } catch {
            update(job.id) { $0.state = .failed; $0.errorMessage = "文件导入失败：\(error.localizedDescription)" }
            saveJobs()
            return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: finalFileURL(job).path))?[.size] as? NSNumber
        update(job.id) {
            $0.state = .completed
            $0.totalBytes = size?.int64Value ?? 0
            $0.finishedAt = Date()
        }
        applyIPAIdentity(jobID: job.id)
        progress[job.id] = 1
        saveJobs()
        if let done = jobs.first(where: { $0.id == job.id }), done.dispatchState != .succeeded {
            onJobCompleted?(done)
        }
    }

    /// Replaces a link job's placeholder identity with the downloaded
    /// IPA's real bundle ID/name/version. When the same app+version was
    /// already installed through a catalog download, the link job is
    /// marked installed instead of dispatching a duplicate.
    private func applyIPAIdentity(jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.isLinkDownload == true,
              let info = IPAInspector.inspect(finalFileURL(job)) else { return }
        update(jobID) {
            if let bid = info.bundleIdentifier, !bid.isEmpty { $0.bundleIdentifier = bid }
            if let name = info.name, !name.isEmpty { $0.appName = name }
            if let version = info.version, !version.isEmpty { $0.version = version }
            if let build = info.build, !build.isEmpty { $0.build = build }
            if $0.bundleIdentifier == SelfUpdate.bundleID { $0.isSelfUpdate = true }
        }
        if let iconData = info.iconData, !iconData.isEmpty {
            let iconFile = jobDirectory(jobID).appending(path: "icon.png", directoryHint: .notDirectory)
            if (try? iconData.write(to: iconFile, options: [.atomic])) != nil {
                update(jobID) { $0.iconURL = iconFile.absoluteString }
            }
        }
        guard let updated = jobs.first(where: { $0.id == jobID }) else { return }
        // A link download of SourceBox itself becomes a self-update: the
        // host performs the swap. Already-current builds need no dispatch.
        if updated.selfUpdate {
            if SelfUpdate.isCurrent(version: updated.version, build: updated.build) {
                update(jobID) {
                    $0.dispatchState = .succeeded
                    $0.dispatchMessage = "已是当前版本，无需更新"
                }
            }
            return
        }
        let installedSibling = jobs.first {
            $0.id != jobID && $0.bundleIdentifier == updated.bundleIdentifier
                && $0.version == updated.version && $0.state == .completed
                && $0.dispatchState == .succeeded
        }
        if installedSibling != nil {
            update(jobID) {
                $0.dispatchState = .succeeded
                $0.dispatchMessage = "相同版本已在容器中"
            }
        } else {
            removeSiblings(of: updated)
        }
    }

    func pause(_ job: DownloadJob) {
        // Produce resume data per in-flight segment BEFORE marking
        // paused: a plain cancel throws away the partial bytes in
        // the system's temp file, so resume restarted from zero.
        let jobID = job.id
        let live = tasks.filter { $0.value.jobID == jobID }
        for (taskID, info) in live {
            tasks[taskID] = nil
            guard let task = taskObjects[taskID] else { continue }
            taskObjects[taskID] = nil
            task.cancel(byProducingResumeData: { [weak self] data in
                Task { @MainActor in
                    guard let self else { return }
                    if let data, !data.isEmpty {
                        try? data.write(to: self.resumeDataURL(jobID, info.segment), options: [.atomic])
                    }
                    if var segs = self.segments[jobID], segs.indices.contains(info.segment) {
                        let accounted = Self.accountedWritten(info: info, segment: segs[info.segment])
                        segs[info.segment].written = max(segs[info.segment].written, accounted)
                        segs[info.segment].hasResumeData = data?.isEmpty == false
                        self.segments[jobID] = segs
                    }
                    self.saveSegments(jobID)
                    self.updateProgress(jobID: jobID)
                }
            })
        }
        activeJobIDs.remove(jobID)
        update(jobID) { $0.state = .paused }
        saveSegments(jobID)
        saveJobs()
        pumpQueue()
    }

    /// Segment bytes accounted by a task's last progress report.
    /// Resume-data tasks may report either the full segment length
    /// or just the remainder as expected; both shapes resolve here.
    private static func accountedWritten(info: TaskInfo, segment: SegmentState) -> Int64 {
        if info.lastTaskExpected == segment.length, segment.length > 0 {
            return min(info.lastTaskBytes, segment.length)
        }
        let total = info.baseWritten + info.lastTaskBytes
        return segment.length > 0 ? min(total, segment.length) : total
    }

    func resume(_ job: DownloadJob) {
        update(job.id) { $0.state = .queued; $0.errorMessage = nil }
        saveJobs()
        pumpQueue()
    }

    func cancel(_ job: DownloadJob) {
        cancelTasks(jobID: job.id)
        activeJobIDs.remove(job.id)
        try? FileManager.default.removeItem(at: jobDirectory(job.id))
        jobs.removeAll { $0.id == job.id }
        progress[job.id] = nil
        speeds[job.id] = nil
        segments[job.id] = nil
        saveJobs()
        pumpQueue()
    }

    func deleteCompleted(_ job: DownloadJob) {
        try? FileManager.default.removeItem(at: jobDirectory(job.id))
        jobs.removeAll { $0.id == job.id }
        progress[job.id] = nil
        saveJobs()
    }

    func clearFinished() {
        for job in jobs where job.state == .completed {
            try? FileManager.default.removeItem(at: jobDirectory(job.id))
        }
        jobs.removeAll { $0.state == .completed }
        saveJobs()
    }

    func updateDispatch(_ jobID: UUID, state: DispatchState, message: String?, zeusRequestID: UUID? = nil) {
        update(jobID) {
            $0.dispatchState = state
            $0.dispatchMessage = message
            if let zeusRequestID { $0.zeusRequestID = zeusRequestID }
        }
        if state == .succeeded, let job = jobs.first(where: { $0.id == jobID }) {
            removeSiblings(of: job)
        }
        saveJobs()
    }

    /// Drops other records for the same app+version (and their files),
    /// keeping exactly one row per install.
    private func removeSiblings(of job: DownloadJob) {
        let siblings = jobs.filter {
            $0.id != job.id && $0.bundleIdentifier == job.bundleIdentifier && $0.version == job.version
        }
        guard !siblings.isEmpty else { return }
        for sibling in siblings {
            cancelTasks(jobID: sibling.id)
            activeJobIDs.remove(sibling.id)
            try? FileManager.default.removeItem(at: jobDirectory(sibling.id))
            progress[sibling.id] = nil
            speeds[sibling.id] = nil
            segments[sibling.id] = nil
        }
        let ids = Set(siblings.map { $0.id })
        jobs.removeAll { ids.contains($0.id) }
    }

    func job(forBundleID bundleID: String, version: String) -> DownloadJob? {
        jobs.first { $0.bundleIdentifier == bundleID && $0.version == version && $0.state != .completed }
    }

    func downloadedBytes(_ job: DownloadJob) -> Int64 {
        if job.state == .completed { return job.totalBytes }
        return (segments[job.id] ?? loadSegments(job.id)).reduce(0) { $0 + $1.written }
    }

    // MARK: Mirror candidates + speed probe

    /// GitHub-hosted IPAs get mirror fallbacks (CN networks often stall on
    /// the direct route). Non-GitHub URLs have a single candidate.
    private func candidateURLs(for url: URL) -> [URL] {
        var urls = [url]
        let host = url.host?.lowercased() ?? ""
        if host == "raw.githubusercontent.com" || host == "github.com" || host.hasSuffix(".githubusercontent.com") {
            for mirror in ["https://gh-proxy.com/", "https://ghfast.top/", "https://mirror.ghproxy.com/"] {
                if let mirrored = URL(string: mirror + url.absoluteString) {
                    urls.append(mirrored)
                }
            }
        }
        return urls
    }

    private struct ProbeResult {
        var index: Int
        var length: Int64
        var acceptRanges: Bool
        var elapsed: TimeInterval
        var etag: String?
        var lastModified: String?
    }

    /// Concurrent HEAD probe over candidates; range-capable fastest wins.
    private func probeCandidates(_ candidates: [URL]) async -> ProbeResult? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 {
            return await probeOne(candidates[0], index: 0)
        }
        return await withTaskGroup(of: ProbeResult?.self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask { await self.probeOne(candidate, index: index) }
            }
            var results: [ProbeResult] = []
            for await result in group {
                if let result { results.append(result) }
            }
            let ranged = results.filter { $0.acceptRanges && $0.length > 0 }
            if let best = ranged.min(by: { $0.elapsed < $1.elapsed }) { return best }
            return results.min(by: { $0.elapsed < $1.elapsed })
        }
    }

    private func probeOne(_ url: URL, index: Int) async -> ProbeResult? {
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        head.timeoutInterval = 8
        let started = Date()
        if let (_, response) = try? await URLSession.shared.data(for: head),
           let http = response as? HTTPURLResponse, http.statusCode == 200 {
            let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
            if acceptRanges, http.expectedContentLength > 0 {
                return ProbeResult(
                    index: index,
                    length: http.expectedContentLength,
                    acceptRanges: true,
                    elapsed: Date().timeIntervalSince(started),
                    etag: http.value(forHTTPHeaderField: "ETag"),
                    lastModified: http.value(forHTTPHeaderField: "Last-Modified")
                )
            }
            // HEAD answered but proved nothing about ranges (many
            // NAS/PHP download endpoints omit Accept-Ranges on HEAD
            // yet honor Range on GET): fall through to the ranged
            // GET probe instead of planning a single stream.
            if let ranged = await probeRangeGET(url, index: index, started: started) {
                return ranged
            }
            return ProbeResult(
                index: index,
                length: http.expectedContentLength,
                acceptRanges: acceptRanges,
                elapsed: Date().timeIntervalSince(started),
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified")
            )
        }
        // HEAD failed outright (the 聚合 Synology NAS answers HEAD
        // with 501 Unsupported method): a HEAD-only probe planned
        // every NAS download as ONE connection, so per-connection
        // throttling on the phone's path capped it at ~20-30 KB/s.
        // The ranged GET probe is the ground truth for Range.
        return await probeRangeGET(url, index: index, started: started)
    }

    /// Ground-truth range probe: GET with `Range: bytes=0-0`.
    /// 206 + Content-Range proves range support and total length;
    /// 200 proves the opposite. The body is cancelled as soon as
    /// headers arrive, so a range-ignoring server costs no full
    /// download.
    private func probeRangeGET(_ url: URL, index: Int, started: Date) async -> ProbeResult? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.timeoutInterval = 12
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request),
              let http = response as? HTTPURLResponse else {
            return nil
        }
        bytes.task.cancel()
        let elapsed = Date().timeIntervalSince(started)
        if http.statusCode == 206 {
            var total: Int64 = -1
            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = range.lastIndex(of: "/") {
                total = Int64(range[range.index(after: slash)...]) ?? -1
            }
            return ProbeResult(
                index: index,
                length: total,
                acceptRanges: true,
                elapsed: elapsed,
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified")
            )
        }
        if http.statusCode == 200 {
            return ProbeResult(
                index: index,
                length: http.expectedContentLength,
                acceptRanges: false,
                elapsed: elapsed,
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified")
            )
        }
        return nil
    }

    // MARK: Scheduling

    private func pumpQueue() {
        for job in jobs.reversed() where job.state == .queued {
            guard activeJobIDs.count < maxConcurrentJobs else { return }
            activeJobIDs.insert(job.id)
            update(job.id) { $0.state = .downloading }
            Task { await start(jobID: job.id) }
        }
    }

    private func start(jobID: UUID) async {
        guard let job = jobs.first(where: { $0.id == jobID }), let url = job.url else {
            fail(jobID, message: "下载地址无效")
            return
        }
        if segments[jobID] == nil {
            segments[jobID] = loadSegments(jobID)
        }
        // Reconcile written counts with part files (kill-safe resume).
        // Segments holding resume data keep their accounted written:
        // their bytes live in the resume blob, not the part file.
        if var segs = segments[jobID], !segs.isEmpty {
            for index in segs.indices where segs[index].hasResumeData != true {
                segs[index].written = min(partSize(jobID, index), segs[index].length > 0 ? segs[index].length : partSize(jobID, index))
            }
            segments[jobID] = segs
        }
        // Reuse persisted slices only while the server file is the
        // same file (length + ETag/Last-Modified). A changed file
        // restarts clean instead of splicing two versions together.
        if let segs = segments[jobID], !segs.isEmpty, segs.contains(where: { $0.written > 0 }) {
            let candidates = candidateURLs(for: url)
            let candidateIndex = min(job.candidateIndex ?? 0, candidates.count - 1)
            if let probe = await probeOne(candidates[max(0, candidateIndex)], index: candidateIndex),
               !ResumePlanner.canReuse(
                   plannedLength: job.totalBytes, plannedETag: job.etag, plannedModified: job.lastModified,
                   currentLength: probe.length, currentETag: probe.etag, currentModified: probe.lastModified
               ) {
                for index in segs.indices {
                    try? FileManager.default.removeItem(at: partURL(jobID, index))
                    try? FileManager.default.removeItem(at: resumeDataURL(jobID, index))
                }
                segments[jobID] = []
            }
        }
        if (segments[jobID] ?? []).isEmpty {
            let planned = await planSegments(job: job, url: url)
            segments[jobID] = planned.segments
            update(jobID) {
                if planned.total > 0 { $0.totalBytes = planned.total }
                $0.candidateIndex = planned.candidateIndex
                $0.etag = planned.etag
                $0.lastModified = planned.lastModified
                $0.candidateFailStreak = 0
            }
            saveSegments(jobID)
            saveJobs()
        }
        guard let segs = segments[jobID] else {
            fail(jobID, message: "下载计划生成失败")
            return
        }
        if segs.allSatisfy({ $0.isComplete }) {
            finalize(jobID: jobID)
            return
        }
        // Start at 4 slices: a 2-start ramp left ~17% completion
        // time on the table in slow-source simulation, while 4 is
        // still gentle on flood-sensitive hosts.
        segmentCaps[jobID] = min(4, segs.count)
        capRampAt[jobID] = Date()
        lastByteGrowth[jobID] = (segs.reduce(0) { $0 + $1.written }, Date())
        fillSegmentSlots(jobID: jobID)
    }

    private func planSegments(job: DownloadJob, url: URL) async -> (segments: [SegmentState], total: Int64, candidateIndex: Int, etag: String?, lastModified: String?) {
        let candidates = candidateURLs(for: url)
        if let probe = await probeCandidates(candidates) {
            let length = probe.length
            if length > 8 * 1024 * 1024, probe.acceptRanges {
                // Single-host sources (NAS stores: no mirrors) get
                // smaller slices and more of them: per-connection
                // throttling on the phone's path is multiplied by
                // parallelism, and the adaptive cap still starts at
                // 2 and only ramps while bytes flow. Mirror-capable
                // hosts keep 8 MB slices.
                let slowHost = candidates.count == 1
                let sliceBytes: Int64 = slowHost ? 4 * 1024 * 1024 : 8 * 1024 * 1024
                let maxCount = slowHost ? 12 : 8
                let count = min(maxCount, max(2, Int(length / sliceBytes)))
                var segs: [SegmentState] = []
                let chunk = length / Int64(count)
                for i in 0..<count {
                    let start = Int64(i) * chunk
                    let end = i == count - 1 ? length - 1 : start + chunk - 1
                    segs.append(SegmentState(start: start, end: end, written: 0))
                }
                return (segs, length, probe.index, probe.etag, probe.lastModified)
            }
            if length > 0 {
                return ([SegmentState(start: 0, end: length - 1, written: 0)], length, probe.index, probe.etag, probe.lastModified)
            }
        }
        // Probe failed everywhere: single stream on the direct URL, size
        // from source metadata when known.
        let end: Int64 = job.totalBytes > 0 ? job.totalBytes - 1 : -1
        return ([SegmentState(start: 0, end: end, written: 0)], job.totalBytes, 0, nil, nil)
    }

    /// Starts pending segments up to the job's adaptive cap.
    /// The cap ramps 2 → max while bytes flow and backs off on
    /// stalls (see updateProgress), so slow hosts are not flooded
    /// into collapse and fast hosts still parallelize.
    private func fillSegmentSlots(jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.state == .downloading,
              let segs = segments[jobID] else { return }
        let cap = segmentCaps[jobID] ?? 2
        var active = tasks.values.filter { $0.jobID == jobID }.count
        for (index, segment) in segs.enumerated() where !segment.isComplete {
            if active >= cap { break }
            if tasks.values.contains(where: { $0.jobID == jobID && $0.segment == index }) { continue }
            startSegment(jobID: jobID, index: index)
            active += 1
        }
    }

    private func startSegment(jobID: UUID, index: Int) {
        guard let job = jobs.first(where: { $0.id == jobID }), let baseURL = job.url,
              var segs = segments[jobID], segs.indices.contains(index) else { return }
        let segment = segs[index]
        let candidates = candidateURLs(for: baseURL)
        let candidateIndex = min(job.candidateIndex ?? 0, candidates.count - 1)
        let url = candidates[max(0, candidateIndex)]
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        let segmented = segs.count > 1
        var rangeRequested = false
        if segmented || segment.written > 0 {
            let from = segment.start + segment.written
            if segment.end >= from {
                request.setValue("bytes=\(from)-\(segment.end)", forHTTPHeaderField: "Range")
                rangeRequested = true
            }
        }
        // Resume data first: it continues the exact byte offset the
        // pause captured (with If-Range validation by URLSession).
        // Only missing ranges are ever requested.
        if segment.hasResumeData == true,
           let blob = try? Data(contentsOf: resumeDataURL(jobID, index)), !blob.isEmpty {
            let task = session.downloadTask(withResumeData: blob)
            task.taskDescription = "\(jobID.uuidString)|\(index)|\(segment.written)|1"
            tasks[task.taskIdentifier] = TaskInfo(
                jobID: jobID, segment: index, baseWritten: segment.written,
                rangeRequested: true, fromResumeData: true
            )
            taskObjects[task.taskIdentifier] = task
            task.resume()
            return
        }
        let task = session.downloadTask(with: request)
        task.taskDescription = "\(jobID.uuidString)|\(index)|\(segment.written)|\(rangeRequested ? 1 : 0)"
        tasks[task.taskIdentifier] = TaskInfo(jobID: jobID, segment: index, baseWritten: segment.written, rangeRequested: rangeRequested)
        taskObjects[task.taskIdentifier] = task
        task.resume()
    }

    /// Segment failure handling: backoff + rotate to the next mirror
    /// candidate; give up after 3 retries.
    private func retrySegment(jobID: UUID, index: Int, error: Error) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.state == .downloading else { return }
        let key = "\(jobID.uuidString)-\(index)"
        let retries = (segmentRetries[key] ?? 0) + 1
        segmentRetries[key] = retries
        guard retries <= 3 else {
            fail(jobID, message: error.localizedDescription)
            return
        }
        // Sticky mirror: rotate hosts only on a sustained failure
        // streak (>= 2 consecutive segment failures with no success
        // between). Rotating on every retry flapped between hosts
        // and made throughput swing 400KB/s → 20KB/s.
        let streak = (job.candidateFailStreak ?? 0) + 1
        update(jobID) { $0.candidateFailStreak = streak }
        if streak >= 2, let url = job.url {
            let candidates = candidateURLs(for: url)
            if candidates.count > 1 {
                let next = ((job.candidateIndex ?? 0) + 1) % candidates.count
                update(jobID) { $0.candidateIndex = next; $0.candidateFailStreak = 0 }
            }
        }
        saveJobs()
        // Reconcile with the part file before restarting the segment
        // (resume-data segments keep their accounted bytes).
        if var segs = segments[jobID], segs.indices.contains(index), segs[index].hasResumeData != true {
            segs[index].written = partSize(jobID, index)
            segments[jobID] = segs
            saveSegments(jobID)
        }
        let delay = [2.0, 5.0, 10.0][retries - 1]
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard let current = self.jobs.first(where: { $0.id == jobID }), current.state == .downloading else { return }
            self.fillSegmentSlots(jobID: jobID)
        }
    }

    private func cancelTasks(jobID: UUID) {
        let ids = tasks.filter { $0.value.jobID == jobID }.map { $0.key }
        for id in ids { tasks[id] = nil; taskObjects[id] = nil }
        session.getAllTasks { all in
            for task in all where ids.contains(task.taskIdentifier) {
                task.cancel()
            }
        }
    }

    /// Foreground return: background-session transfers may have
    /// finished, stalled, or been reclaimed while suspended (as a
    /// container guest the host's suspension can pause them).
    /// Reconcile live tasks and restart any missing segments from
    /// their persisted offsets.
    func resumeAfterForeground() {
        session.getAllTasks { [weak self] all in
            Task { @MainActor in
                guard let self else { return }
                var live: Set<Int> = []
                for task in all {
                    guard let download = task as? URLSessionDownloadTask,
                          let description = download.taskDescription,
                          let info = Self.parseTaskDescription(description) else { continue }
                    live.insert(download.taskIdentifier)
                    if self.tasks[download.taskIdentifier] == nil,
                       self.jobs.contains(where: { $0.id == info.jobID }) {
                        if self.segments[info.jobID] == nil {
                            self.segments[info.jobID] = self.loadSegments(info.jobID)
                        }
                        self.tasks[download.taskIdentifier] = info
                        self.taskObjects[download.taskIdentifier] = download
                    }
                }
                for job in self.jobs where job.state == .downloading {
                    self.activeJobIDs.insert(job.id)
                    if self.segments[job.id] == nil {
                        self.segments[job.id] = self.loadSegments(job.id)
                    }
                    self.fillSegmentSlots(jobID: job.id)
                }
                self.pumpQueue()
            }
        }
    }

    /// Reattaches download tasks that survived termination and auto-resumes
    /// jobs whose tasks are gone.
    private func reattachBackgroundTasks() {
        session.getAllTasks { [weak self] all in
            Task { @MainActor in
                guard let self else { return }
                var liveJobs: Set<UUID> = []
                for task in all {
                    guard let download = task as? URLSessionDownloadTask,
                          let description = download.taskDescription,
                          let info = Self.parseTaskDescription(description) else { continue }
                    guard self.jobs.contains(where: { $0.id == info.jobID }) else {
                        download.cancel()
                        continue
                    }
                    if self.segments[info.jobID] == nil {
                        self.segments[info.jobID] = self.loadSegments(info.jobID)
                    }
                    self.tasks[download.taskIdentifier] = info
                    liveJobs.insert(info.jobID)
                }
                for job in self.jobs where job.state == .downloading {
                    if liveJobs.contains(job.id) {
                        self.activeJobIDs.insert(job.id)
                    } else {
                        self.update(job.id) { $0.state = .queued }
                    }
                }
                self.saveJobs()
                self.pumpQueue()
            }
        }
    }

    private static func parseTaskDescription(_ description: String) -> TaskInfo? {
        let parts = description.split(separator: "|")
        guard parts.count == 4, let jobID = UUID(uuidString: String(parts[0])),
              let segment = Int(parts[1]), let base = Int64(parts[2]) else { return nil }
        return TaskInfo(jobID: jobID, segment: segment, baseWritten: base, rangeRequested: parts[3] == "1")
    }

    private func finalize(jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), let segs = segments[jobID] else { return }
        let final = finalFileURL(job)
        let fm = FileManager.default
        try? fm.removeItem(at: final)
        fm.createFile(atPath: final.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: final) else {
            fail(jobID, message: "无法合并下载文件")
            return
        }
        var total: Int64 = 0
        for index in segs.indices {
            let part = partURL(jobID, index)
            guard let input = try? FileHandle(forReadingFrom: part) else {
                try? out.close()
                fail(jobID, message: "下载分片缺失")
                return
            }
            while let chunk = try? input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try? out.write(contentsOf: chunk)
                total += Int64(chunk.count)
            }
            try? input.close()
        }
        try? out.close()
        if job.totalBytes > 0, total != job.totalBytes {
            fail(jobID, message: "文件大小校验失败（\(total)/\(job.totalBytes)）")
            return
        }
        for index in segs.indices {
            try? fm.removeItem(at: partURL(jobID, index))
        }
        activeJobIDs.remove(jobID)
        update(jobID) {
            $0.state = .completed
            $0.totalBytes = total
            $0.finishedAt = Date()
            $0.errorMessage = nil
        }
        progress[jobID] = 1
        speeds[jobID] = nil
        // Link jobs learn their real identity from the IPA itself before
        // dispatch (catalog jobs keep the source-provided identity).
        applyIPAIdentity(jobID: jobID)
        saveJobs()
        if let done = jobs.first(where: { $0.id == jobID }), done.dispatchState != .succeeded {
            onJobCompleted?(done)
        }
        pumpQueue()
    }

    private func fail(_ jobID: UUID, message: String) {
        cancelTasks(jobID: jobID)
        activeJobIDs.remove(jobID)
        update(jobID) { $0.state = .failed; $0.errorMessage = message }
        saveSegments(jobID)
        saveJobs()
        pumpQueue()
    }

    private func updateProgress(jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }), let segs = segments[jobID] else { return }
        let written = segs.reduce(0) { $0 + $1.written }
        let total = job.totalBytes > 0 ? job.totalBytes : segs.reduce(0) { $0 + $1.length }
        let now = Date()
        if total > 0, now.timeIntervalSince(lastProgressPublish[jobID] ?? .distantPast) >= 0.25 {
            progress[jobID] = min(1, Double(written) / Double(total))
            lastProgressPublish[jobID] = now
        }
        if let sample = speedSamples[jobID] {
            let dt = now.timeIntervalSince(sample.time)
            if dt >= 1.0 {
                // EMA-smoothed display speed: raw per-sample rates
                // swung 400KB/s → 20KB/s between segment completions.
                let instant = max(0, Double(written - sample.bytes) / dt)
                let previous = speeds[jobID] ?? instant
                speeds[jobID] = previous * 0.65 + instant * 0.35
                speedSamples[jobID] = (written, now)
            }
        } else {
            speedSamples[jobID] = (written, now)
        }
        // Adaptive segment concurrency: ramp up every 2s while bytes
        // flow; back off when the aggregate stalls for 8s.
        if let growth = lastByteGrowth[jobID] {
            if written > growth.bytes {
                lastByteGrowth[jobID] = (written, now)
                let maxCap = min(12, (segments[jobID] ?? []).count)
                if now.timeIntervalSince(capRampAt[jobID] ?? .distantPast) >= 2,
                   (segmentCaps[jobID] ?? 2) < maxCap {
                    segmentCaps[jobID] = (segmentCaps[jobID] ?? 2) + 1
                    capRampAt[jobID] = now
                    fillSegmentSlots(jobID: jobID)
                }
            } else if now.timeIntervalSince(growth.time) > 8, (segmentCaps[jobID] ?? 2) > 2 {
                segmentCaps[jobID] = max(2, (segmentCaps[jobID] ?? 2) - 1)
                lastByteGrowth[jobID] = (written, now)
                capRampAt[jobID] = now
            }
        } else {
            lastByteGrowth[jobID] = (written, now)
        }
        if now.timeIntervalSince(lastSegmentSave[jobID] ?? .distantPast) >= 2 {
            lastSegmentSave[jobID] = now
            saveSegments(jobID)
        }
    }

    // MARK: Persistence

    private func update(_ jobID: UUID, _ mutate: (inout DownloadJob) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        mutate(&jobs[idx])
    }

    private func saveJobs() {
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        // Keep the previous good copy so a crash mid-write can't wipe the
        // download list (same last-good policy as SourceStore state).
        let backup = downloadsRoot.appending(path: "jobs.json.bak", directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: jobsFile.path) {
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: jobsFile, to: backup)
        }
        try? data.write(to: jobsFile, options: [.atomic])
    }

    private func loadJobs() {
        let backup = downloadsRoot.appending(path: "jobs.json.bak", directoryHint: .notDirectory)
        var decoded: [DownloadJob]?
        for candidate in [jobsFile, backup] {
            if let data = try? Data(contentsOf: candidate),
               let value = try? JSONDecoder().decode([DownloadJob].self, from: data) {
                decoded = value
                break
            }
        }
        guard let decoded else { return }
        // Collapse duplicates from older builds: one record per app+version,
        // keeping the most-advanced state (installed > completed > active).
        func rank(_ job: DownloadJob) -> Int {
            switch (job.state, job.dispatchState) {
            case (.completed, .succeeded): return 5
            case (.completed, _): return 4
            case (.downloading, _), (.paused, _), (.queued, _): return 3
            case (.failed, _): return 1
            }
        }
        var best: [String: DownloadJob] = [:]
        for job in decoded {
            let key = job.bundleIdentifier + "|" + job.version
            if let existing = best[key], rank(existing) >= rank(job) { continue }
            best[key] = job
        }
        let keptIDs = Set(best.values.map { $0.id })
        for job in decoded where !keptIDs.contains(job.id) {
            try? FileManager.default.removeItem(at: jobDirectory(job.id))
        }
        // Downloading/queued jobs keep their state: reattachBackgroundTasks
        // either reattaches live tasks or requeues them for auto-resume.
        jobs = decoded.filter { keptIDs.contains($0.id) }
        for job in jobs where job.state == .completed {
            progress[job.id] = 1
        }
        if jobs.count != decoded.count { saveJobs() }
    }

    private func segmentsFile(_ jobID: UUID) -> URL {
        jobDirectory(jobID).appending(path: "segments.json", directoryHint: .notDirectory)
    }

    private func saveSegments(_ jobID: UUID) {
        guard let segs = segments[jobID], let data = try? JSONEncoder().encode(segs) else { return }
        try? data.write(to: segmentsFile(jobID), options: [.atomic])
    }

    private func loadSegments(_ jobID: UUID) -> [SegmentState] {
        guard let data = try? Data(contentsOf: segmentsFile(jobID)),
              let segs = try? JSONDecoder().decode([SegmentState].self, from: data) else { return [] }
        // Reconcile with actual part sizes. Segments holding resume
        // data keep their accounted written: those bytes live in
        // the resume blob, not the part file, and clobbering them
        // here restarted paused downloads from zero.
        return segs.enumerated().map { index, seg in
            var seg = seg
            if seg.hasResumeData != true {
                seg.written = partSize(jobID, index)
            }
            return seg
        }
    }
}

extension DownloadEngine: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            guard var info = self.tasks[taskID], var segs = self.segments[info.jobID],
                  segs.indices.contains(info.segment) else { return }
            info.lastTaskBytes = totalBytesWritten
            info.lastTaskExpected = totalBytesExpectedToWrite
            self.tasks[taskID] = info
            segs[info.segment].written = Self.accountedWritten(info: info, segment: segs[info.segment])
            self.segments[info.jobID] = segs
            self.updateProgress(jobID: info.jobID)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let taskID = downloadTask.taskIdentifier
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        // Move the temp file out before this callback returns.
        let moved = FileManager.default.temporaryDirectory.appending(path: "sourcebox-seg-\(UUID().uuidString)")
        let movedOK = (try? FileManager.default.moveItem(at: location, to: moved)) != nil
        Task { @MainActor in
            guard let info = self.tasks[taskID] else {
                if movedOK { try? FileManager.default.removeItem(at: moved) }
                return
            }
            self.tasks[taskID] = nil
            self.taskObjects[taskID] = nil
            guard let job = self.jobs.first(where: { $0.id == info.jobID }), job.state == .downloading else {
                if movedOK { try? FileManager.default.removeItem(at: moved) }
                return
            }
            guard movedOK else {
                self.retrySegment(jobID: info.jobID, index: info.segment, error: URLError(.cannotCreateFile))
                return
            }
            if status >= 400 {
                try? FileManager.default.removeItem(at: moved)
                self.retrySegment(jobID: info.jobID, index: info.segment, error: URLError(.badServerResponse))
                return
            }
            guard var segs = self.segments[info.jobID], segs.indices.contains(info.segment) else {
                try? FileManager.default.removeItem(at: moved)
                return
            }
            // Server ignored Range on a multi-segment job: this temp file is
            // the whole file. Take over as a single segment.
            if status == 200, info.rangeRequested, segs.count > 1 {
                self.cancelTasks(jobID: info.jobID)
                let part = self.partURL(info.jobID, 0)
                try? FileManager.default.removeItem(at: part)
                try? FileManager.default.moveItem(at: moved, to: part)
                let size = self.partSize(info.jobID, 0)
                self.segments[info.jobID] = [SegmentState(start: 0, end: size - 1, written: size)]
                self.update(info.jobID) { $0.totalBytes = size }
                self.saveSegments(info.jobID)
                self.finalize(jobID: info.jobID)
                return
            }
            // Append the downloaded remainder to the part file.
            // A resume-data task's temp file already holds the
            // segment's full bytes (prefix + remainder), so it
            // replaces the part instead of appending.
            let part = self.partURL(info.jobID, info.segment)
            if info.baseWritten == 0 || info.fromResumeData {
                try? FileManager.default.removeItem(at: part)
                try? FileManager.default.moveItem(at: moved, to: part)
                try? FileManager.default.removeItem(at: self.resumeDataURL(info.jobID, info.segment))
                segs[info.segment].hasResumeData = false
            } else {
                if let out = try? FileHandle(forWritingTo: part),
                   let input = try? FileHandle(forReadingFrom: moved) {
                    _ = try? out.seekToEnd()
                    while let chunk = try? input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                        try? out.write(contentsOf: chunk)
                    }
                    try? input.close()
                    try? out.close()
                }
                try? FileManager.default.removeItem(at: moved)
            }
            segs[info.segment].written = self.partSize(info.jobID, info.segment)
            if segs[info.segment].end < 0 {
                segs[info.segment].end = segs[info.segment].start + segs[info.segment].written - 1
                self.update(info.jobID) { $0.totalBytes = segs[info.segment].written }
            }
            self.segments[info.jobID] = segs
            self.saveSegments(info.jobID)
            self.updateProgress(jobID: info.jobID)
            // A success clears the candidate failure streak (sticky
            // mirror: only sustained failure rotates hosts).
            self.update(info.jobID) { $0.candidateFailStreak = 0 }
            if segs.allSatisfy({ $0.isComplete }) {
                self.finalize(jobID: info.jobID)
            } else {
                self.fillSegmentSlots(jobID: info.jobID)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        Task { @MainActor in
            guard let info = self.tasks[taskID] else { return }
            self.tasks[taskID] = nil
            self.taskObjects[taskID] = nil
            guard let job = self.jobs.first(where: { $0.id == info.jobID }), job.state == .downloading else { return }
            if let error {
                let nsError = error as NSError
                if nsError.code == NSURLErrorCancelled { return }
                // Resume data rejected (file changed / server lost
                // the range): drop the blob, reconcile from the part
                // file, and retry as a plain Range request.
                if info.fromResumeData {
                    try? FileManager.default.removeItem(at: self.resumeDataURL(info.jobID, info.segment))
                    if var segs = self.segments[info.jobID], segs.indices.contains(info.segment) {
                        segs[info.segment].hasResumeData = false
                        segs[info.segment].written = self.partSize(info.jobID, info.segment)
                        self.segments[info.jobID] = segs
                        self.saveSegments(info.jobID)
                    }
                }
                self.retrySegment(jobID: info.jobID, index: info.segment, error: error)
                return
            }
            // Completed without a finish callback (shouldn't happen for
            // download tasks); reconcile from disk.
            if var segs = self.segments[info.jobID], segs.indices.contains(info.segment) {
                segs[info.segment].written = self.partSize(info.jobID, info.segment)
                self.segments[info.jobID] = segs
                self.saveSegments(info.jobID)
                if segs.allSatisfy({ $0.isComplete }) {
                    self.finalize(jobID: info.jobID)
                }
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            Self.backgroundCompletionHandler?()
            Self.backgroundCompletionHandler = nil
        }
    }
}
