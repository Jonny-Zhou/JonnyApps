import Foundation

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

    var url: URL? { URL(string: urlString) }
}

struct SegmentState: Codable, Sendable {
    var start: Int64
    var end: Int64 // inclusive; -1 when unknown (single stream)
    var written: Int64

    var length: Int64 { end >= start ? end - start + 1 : 0 }
    var isComplete: Bool { end >= start && written >= length }
}

/// Segmented downloader: probes Range support, downloads in parallel parts
/// with per-part resume, falls back to a single stream otherwise. Parts are
/// kept on disk so pause/relaunch resumes instead of restarting.
@MainActor
final class DownloadEngine: NSObject, ObservableObject {
    @Published private(set) var jobs: [DownloadJob] = []
    @Published private(set) var progress: [UUID: Double] = [:]
    @Published private(set) var speeds: [UUID: Double] = [:]

    var onJobCompleted: ((DownloadJob) -> Void)?

    private let maxConcurrentJobs = 2
    private var session: URLSession!
    private var segments: [UUID: [SegmentState]] = [:]
    private var tasks: [Int: (jobID: UUID, segment: Int)] = [:]
    private var handles: [Int: FileHandle] = [:]
    private var speedSamples: [UUID: (bytes: Int64, time: Date)] = [:]
    private var activeJobIDs: Set<UUID> = []

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        loadJobs()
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

    private var jobsFile: URL {
        downloadsRoot.appending(path: "jobs.json", directoryHint: .notDirectory)
    }

    // MARK: Queue API

    func enqueue(app: CatalogApp, version: AltVersion) {
        // One record per app+version: an active job absorbs the tap, a
        // completed job re-dispatches instead of downloading again (this
        // used to stack duplicate rows: one 已安装, one 发送失败).
        let siblings = jobs.filter { $0.bundleIdentifier == app.app.bundleIdentifier && $0.version == version.version }
        if let active = siblings.first(where: { $0.state == .downloading || $0.state == .queued || $0.state == .paused }) {
            _ = active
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
            finishedAt: nil
        )
        jobs.insert(job, at: 0)
        try? FileManager.default.createDirectory(at: jobDirectory(job.id), withIntermediateDirectories: true)
        saveJobs()
        pumpQueue()
    }

    func pause(_ job: DownloadJob) {
        cancelTasks(jobID: job.id)
        activeJobIDs.remove(job.id)
        update(job.id) { $0.state = .paused }
        saveSegments(job.id)
        saveJobs()
        pumpQueue()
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
        if (segments[jobID] ?? []).isEmpty {
            let planned = await planSegments(url: url, expectedSize: job.totalBytes)
            segments[jobID] = planned.segments
            if planned.total > 0 {
                update(jobID) { $0.totalBytes = planned.total }
            }
            saveSegments(jobID)
        }
        guard let segs = segments[jobID] else {
            fail(jobID, message: "下载计划生成失败")
            return
        }
        var startedAny = false
        for (index, segment) in segs.enumerated() where !segment.isComplete {
            startSegment(jobID: jobID, index: index, segment: segment, url: url)
            startedAny = true
        }
        if !startedAny {
            finalize(jobID: jobID)
        }
    }

    private func planSegments(url: URL, expectedSize: Int64) async -> (segments: [SegmentState], total: Int64) {
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        head.timeoutInterval = 30
        if let (_, response) = try? await URLSession.shared.data(for: head),
           let http = response as? HTTPURLResponse, http.statusCode == 200 {
            let length = http.expectedContentLength
            let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased()
            if length > 20 * 1024 * 1024, acceptRanges.contains("bytes") {
                let count = min(6, max(2, Int(length / (16 * 1024 * 1024))))
                var segs: [SegmentState] = []
                let chunk = length / Int64(count)
                for i in 0..<count {
                    let start = Int64(i) * chunk
                    let end = i == count - 1 ? length - 1 : start + chunk - 1
                    segs.append(SegmentState(start: start, end: end, written: 0))
                }
                return (segs, length)
            }
            if length > 0 {
                return ([SegmentState(start: 0, end: length - 1, written: 0)], length)
            }
        }
        // Probe failed: single stream, size from source metadata when known.
        let end: Int64 = expectedSize > 0 ? expectedSize - 1 : -1
        return ([SegmentState(start: 0, end: end, written: 0)], expectedSize)
    }

    private func startSegment(jobID: UUID, index: Int, segment: SegmentState, url: URL) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        let segmented = (segments[jobID]?.count ?? 1) > 1
        if segmented || segment.written > 0 {
            let from = segment.start + segment.written
            if segment.end >= from {
                request.setValue("bytes=\(from)-\(segment.end)", forHTTPHeaderField: "Range")
            }
        }
        let part = partURL(jobID, index)
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: part) else {
            fail(jobID, message: "无法写入下载文件")
            return
        }
        _ = try? handle.seekToEnd()
        let task = session.dataTask(with: request)
        tasks[task.taskIdentifier] = (jobID, index)
        handles[task.taskIdentifier] = handle
        task.resume()
    }

    private func cancelTasks(jobID: UUID) {
        for (taskID, info) in tasks where info.jobID == jobID {
            session.getAllTasks { all in
                for task in all where task.taskIdentifier == taskID {
                    task.cancel()
                }
            }
            if let handle = handles[taskID] {
                try? handle.close()
                handles[taskID] = nil
            }
            tasks[taskID] = nil
        }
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
        saveJobs()
        if let done = jobs.first(where: { $0.id == jobID }) {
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
        if total > 0 {
            progress[jobID] = min(1, Double(written) / Double(total))
        }
        let now = Date()
        if let sample = speedSamples[jobID] {
            let dt = now.timeIntervalSince(sample.time)
            if dt >= 0.5 {
                let speed = Double(written - sample.bytes) / dt
                speeds[jobID] = max(0, speed)
                speedSamples[jobID] = (written, now)
            }
        } else {
            speedSamples[jobID] = (written, now)
        }
    }

    // MARK: Persistence

    private func update(_ jobID: UUID, _ mutate: (inout DownloadJob) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        mutate(&jobs[idx])
    }

    private func saveJobs() {
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        try? data.write(to: jobsFile, options: [.atomic])
    }

    private func loadJobs() {
        guard let data = try? Data(contentsOf: jobsFile),
              let decoded = try? JSONDecoder().decode([DownloadJob].self, from: data) else { return }
        let mapped = decoded.map { job in
            var job = job
            if job.state == .downloading || job.state == .queued {
                job.state = .paused
            }
            return job
        }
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
        for job in mapped {
            let key = job.bundleIdentifier + "|" + job.version
            if let existing = best[key], rank(existing) >= rank(job) { continue }
            best[key] = job
        }
        let keptIDs = Set(best.values.map { $0.id })
        for job in mapped where !keptIDs.contains(job.id) {
            try? FileManager.default.removeItem(at: jobDirectory(job.id))
        }
        jobs = mapped.filter { keptIDs.contains($0.id) }
        for job in jobs where job.state == .completed {
            progress[job.id] = 1
        }
        if jobs.count != mapped.count { saveJobs() }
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
        // Reconcile with actual part sizes.
        return segs.enumerated().map { index, seg in
            var seg = seg
            let attrs = try? FileManager.default.attributesOfItem(atPath: partURL(jobID, index).path)
            seg.written = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return seg
        }
    }
}

extension DownloadEngine: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let taskID = dataTask.taskIdentifier
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        Task { @MainActor in
            guard let info = self.tasks[taskID], var segs = self.segments[info.jobID] else {
                completionHandler(.cancel)
                return
            }
            var segment = segs[info.segment]
            let rangeRequested = dataTask.originalRequest?.value(forHTTPHeaderField: "Range") != nil
            if status == 200, rangeRequested, segment.written > 0 {
                // Server ignored Range: restart this segment from zero.
                segment.written = 0
                segs[info.segment] = segment
                self.segments[info.jobID] = segs
                if let handle = self.handles[taskID] {
                    try? handle.truncate(atOffset: 0)
                    try? handle.seek(toOffset: 0)
                }
            }
            if status >= 400 {
                completionHandler(.cancel)
                self.fail(info.jobID, message: "服务器返回 \(status)")
                return
            }
            if segment.end < 0, response.expectedContentLength > 0 {
                segment.end = segment.start + response.expectedContentLength - 1
                segs[info.segment] = segment
                self.segments[info.jobID] = segs
                self.update(info.jobID) { $0.totalBytes = response.expectedContentLength }
            }
            completionHandler(.allow)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskID = dataTask.taskIdentifier
        Task { @MainActor in
            guard let info = self.tasks[taskID], var segs = self.segments[info.jobID],
                  let handle = self.handles[taskID] else { return }
            try? handle.write(contentsOf: data)
            segs[info.segment].written += Int64(data.count)
            self.segments[info.jobID] = segs
            self.updateProgress(jobID: info.jobID)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        Task { @MainActor in
            guard let info = self.tasks[taskID] else { return }
            if let handle = self.handles[taskID] {
                try? handle.close()
                self.handles[taskID] = nil
            }
            self.tasks[taskID] = nil
            guard let job = self.jobs.first(where: { $0.id == info.jobID }), job.state == .downloading else { return }
            if let error {
                let nsError = error as NSError
                if nsError.code == NSURLErrorCancelled { return }
                self.fail(info.jobID, message: error.localizedDescription)
                return
            }
            self.saveSegments(info.jobID)
            guard let segs = self.segments[info.jobID] else { return }
            if segs.allSatisfy({ $0.isComplete }) {
                self.finalize(jobID: info.jobID)
            } else if segs[info.segment].end < 0 {
                // Unknown-length single stream finished.
                self.finalize(jobID: info.jobID)
            }
        }
    }
}
