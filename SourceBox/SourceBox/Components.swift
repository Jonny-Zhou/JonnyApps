import ImageIO
import SwiftUI
import UIKit

// MARK: - Icon pipeline (memory + disk cache, downsampled, deduplicated)

/// Shared icon loader. With 20k-app sources the icon pipeline decides
/// whether lists show artwork or letter placeholders, so it is built
/// like a real image cache:
/// - one canonical 256px entry per URL (no per-display-size re-downloads)
/// - NSCache in memory; LRU disk cache (access-touched, size-bounded)
/// - one in-flight task per URL; bounded network concurrency with
///   visible icons jumping ahead of prefetches
/// - retry with backoff across candidates (https upgrade, GitHub
///   mirrors incl. jsDelivr); failures land in a short-TTL negative
///   cache (45s, 404s 10min) instead of letter-fallback forever
/// - decode/downsample/encode off the main thread
final class IconCache: @unchecked Sendable {
    static let shared = IconCache()

    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    /// key → (failedAt, ttl). Inside the TTL the letter fallback shows
    /// without hammering the network; after it the next appearance
    /// retries for real.
    private var negative: [String: (at: Date, ttl: TimeInterval)] = [:]
    private var writesSinceTrim = 0
    private let session: URLSession
    private let diskLimitBytes: Int64 = 200 * 1024 * 1024
    private let canonicalPixel = 256
    private let gate = IconGate(limit: 8)

    private init() {
        memory.countLimit = 800
        memory.totalCostLimit = 96 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
        Task.detached(priority: .background) { [weak self] in self?.trimDiskIfNeeded() }
    }

    private var diskRoot: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let root = base.appending(path: "IconCache", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func cacheKey(url: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    /// Synchronous memory peek so a reused cell shows its icon on the
    /// first frame instead of flashing the letter fallback.
    func peek(_ urlString: String) -> UIImage? {
        memory.object(forKey: cacheKey(url: urlString) as NSString)
    }

    func image(for urlString: String, pointSize: CGFloat) async -> UIImage? {
        await image(for: urlString, priority: .visible)
    }

    func image(for urlString: String, priority: IconGate.Priority) async -> UIImage? {
        let key = cacheKey(url: urlString)
        if let hit = memory.object(forKey: key as NSString) {
            return hit
        }
        if isNegativeFresh(key) { return nil }
        let task = claimTask(key: key, urlString: urlString, priority: priority)
        let result = await task.value
        releaseTask(key: key)
        return result
    }

    /// Warms the cache for icons about to scroll into view. Low
    /// priority: never delays a visible icon, capped queue.
    func prefetch(_ urlStrings: [String]) {
        var queued = 0
        for urlString in urlStrings {
            if queued >= 240 { break }
            let key = cacheKey(url: urlString)
            if memory.object(forKey: key as NSString) != nil { continue }
            if isNegativeFresh(key) { continue }
            lock.lock()
            let busy = inFlight[key] != nil
            lock.unlock()
            if busy { continue }
            queued += 1
            Task.detached(priority: .background) { [weak self] in
                _ = await self?.image(for: urlString, priority: .prefetch)
            }
        }
    }

    private func isNegativeFresh(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = negative[key] else { return false }
        return Date().timeIntervalSince(entry.at) < entry.ttl
    }

    private func markNegative(_ key: String, ttl: TimeInterval) {
        lock.lock()
        negative[key] = (Date(), ttl)
        if negative.count > 4000 {
            negative = negative.filter { Date().timeIntervalSince($0.value.at) < $0.value.ttl }
        }
        lock.unlock()
    }

    // NSLock is unavailable from async contexts; claim/release stay sync.
    private func claimTask(key: String, urlString: String, priority: IconGate.Priority) -> Task<UIImage?, Never> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = inFlight[key] {
            return existing
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.load(urlString: urlString, key: key, priority: priority)
        }
        inFlight[key] = task
        return task
    }

    private func releaseTask(key: String) {
        lock.lock()
        inFlight[key] = nil
        lock.unlock()
    }

    private func load(urlString: String, key: String, priority: IconGate.Priority) async -> UIImage? {
        let diskURL = diskRoot.appending(path: key + ".img", directoryHint: .notDirectory)
        let legacyURL = diskRoot.appending(path: key + ".jpg", directoryHint: .notDirectory)
        for candidate in [diskURL, legacyURL] {
            if let data = try? Data(contentsOf: candidate), let image = UIImage(data: data) {
                memory.setObject(image, forKey: key as NSString, cost: canonicalPixel * canonicalPixel * 4)
                touchIfStale(candidate)
                return image
            }
        }
        if urlString.hasPrefix("file://"), let fileURL = URL(string: urlString),
           let data = try? Data(contentsOf: fileURL),
           let image = downsample(data: data, maxPixel: canonicalPixel) {
            memory.setObject(image, forKey: key as NSString, cost: canonicalPixel * canonicalPixel * 4)
            return image
        }
        guard let url = Self.normalizedURL(urlString) else {
            markNegative(key, ttl: 600)
            return nil
        }
        await gate.acquire(priority)
        let result = await fetchWithRetry(url: url, key: key, diskURL: diskURL)
        await gate.release()
        return result
    }

    private func fetchWithRetry(url: URL, key: String, diskURL: URL) async -> UIImage? {
        let candidates = candidateURLs(for: url)
        var sawNotFound = false
        for round in 0..<3 {
            if round > 0 {
                let backoff = round == 1 ? 0.6 : 2.0
                try? await Task.sleep(for: .seconds(backoff + Double.random(in: 0...0.4)))
            }
            for candidate in candidates {
                var request = URLRequest(url: candidate)
                request.timeoutInterval = 15
                request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                guard let (data, response) = try? await session.data(for: request),
                      let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 404 || http.statusCode == 410 {
                    sawNotFound = true
                    continue
                }
                guard (200...299).contains(http.statusCode), !data.isEmpty,
                      let image = downsample(data: data, maxPixel: canonicalPixel) else { continue }
                memory.setObject(image, forKey: key as NSString, cost: canonicalPixel * canonicalPixel * 4)
                persist(image, to: diskURL)
                return image
            }
        }
        markNegative(key, ttl: sawNotFound ? 600 : 45)
        return nil
    }

    private func persist(_ image: UIImage, to diskURL: URL) {
        let hasAlpha = image.cgImage?.alphaInfo == .premultipliedLast
            || image.cgImage?.alphaInfo == .premultipliedFirst
            || image.cgImage?.alphaInfo == .last
            || image.cgImage?.alphaInfo == .first
        let data = hasAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.85)
        guard let data else { return }
        try? data.write(to: diskURL, options: [.atomic])
        lock.lock()
        writesSinceTrim += 1
        let shouldTrim = writesSinceTrim >= 200
        if shouldTrim { writesSinceTrim = 0 }
        lock.unlock()
        if shouldTrim {
            Task.detached(priority: .background) { [weak self] in self?.trimDiskIfNeeded() }
        }
    }

    /// LRU touch: refresh the access stamp at most hourly so trim
    /// evicts genuinely cold icons, not merely old ones.
    private func touchIfStale(_ url: URL) {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        if let date = values?.contentModificationDate, Date().timeIntervalSince(date) < 3600 { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private static func normalizedURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        if !text.contains("://") { text = "https://" + text }
        text = text.replacingOccurrences(of: " ", with: "%20")
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }

    private func candidateURLs(for url: URL) -> [URL] {
        var urls = [url]
        if url.scheme?.lowercased() == "http",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            if let upgraded = components.url { urls.append(upgraded) }
        }
        let host = url.host?.lowercased() ?? ""
        if host == "raw.githubusercontent.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 4 {
                let jsDelivr = "https://cdn.jsdelivr.net/gh/\(parts[0])/\(parts[1])@\(parts[2])/\(parts.dropFirst(3).joined(separator: "/"))"
                if let mirrored = URL(string: jsDelivr) { urls.append(mirrored) }
            }
            if let mirrored = URL(string: "https://gh-proxy.com/" + url.absoluteString) {
                urls.append(mirrored)
            }
        } else if host == "github.com" {
            if let mirrored = URL(string: "https://gh-proxy.com/" + url.absoluteString) {
                urls.append(mirrored)
            }
        }
        return urls
    }

    private func downsample(data: Data, maxPixel: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }

    private func trimDiskIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: diskRoot,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for file in files {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            total += size
            entries.append((file, size, values?.contentModificationDate ?? .distantPast))
        }
        guard total > diskLimitBytes else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if total <= diskLimitBytes { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

/// Bounded-concurrency gate for icon network loads. Visible icons
/// jump ahead of queued prefetches so scrolling never waits behind
/// speculative work.
final class IconGate: @unchecked Sendable {
    enum Priority { case visible, prefetch }

    private let limit: Int
    private var running = 0
    private var waiters: [(priority: Priority, continuation: CheckedContinuation<Void, Never>)] = []
    private let lock = NSLock()

    init(limit: Int) { self.limit = limit }

    func acquire(_ priority: Priority) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if running < limit {
                running += 1
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append((priority, continuation))
                lock.unlock()
            }
        }
    }

    func release() async {
        lock.lock()
        if let index = waiters.firstIndex(where: { $0.priority == .visible }) ?? waiters.indices.first {
            let next = waiters.remove(at: index)
            lock.unlock()
            next.continuation.resume()
        } else {
            running -= 1
            lock.unlock()
        }
    }
}

/// Icon backed by IconCache with a letter fallback while loading / on failure.
struct CachedIconView: View {
    var iconURL: String?
    var name: String
    var tint: String?
    var size: CGFloat = 56
    var cornerRadius: CGFloat = 14
    var circular: Bool = false

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
        .task(id: iconURL) {
            guard let iconURL else { image = nil; return }
            // First frame from memory when possible (no letter flash on
            // cell reuse); the full load still runs to fill disk hits.
            image = IconCache.shared.peek(iconURL)
            image = await IconCache.shared.image(for: iconURL, pointSize: size)
            // A transient failure (bad network minute) must not pin the
            // letter fallback: retry in place a couple of times while
            // the cell stays on screen.
            for delay in [2.5, 6.0] {
                if image != nil || Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
                image = await IconCache.shared.image(for: iconURL, pointSize: size)
            }
        }
    }

    private var fallback: some View {
        ZStack {
            Color(hex: tint)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

struct AppIconView: View {
    var iconURL: String?
    var name: String
    var tint: String?
    var size: CGFloat = 56
    var cornerRadius: CGFloat = 14

    var body: some View {
        CachedIconView(iconURL: iconURL, name: name, tint: tint, size: size, cornerRadius: cornerRadius)
    }
}

struct SourceIconView: View {
    var iconURL: String?
    var name: String
    var size: CGFloat = 56

    var body: some View {
        CachedIconView(iconURL: iconURL, name: name, tint: nil, size: size, circular: true)
    }
}

// MARK: - Buttons

struct StatePillButton: View {
    var state: AppInstallState
    var speed: Double = 0
    var action: () -> Void
    /// Long-press on a download capsule cancels (tap toggles
    /// pause/resume via `action`).
    var cancelAction: (() -> Void)? = nil

    private var isTransfer: Bool {
        switch state {
        case .preparing, .downloading, .paused, .queued: return true
        default: return false
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if case .preparing(let progress) = state {
                    preparingCapsule(progress: progress)
                } else if case .queued = state {
                    ProgressCapsuleView(progress: 0, text: "等待中", width: 76, height: 30)
                } else if case .downloading(let progress) = state {
                    fillCapsule(progress: progress)
                } else if case .paused(let progress) = state {
                    pausedCapsule(progress: progress)
                } else if case .installing(let since) = state {
                    installingCapsule(since: since)
                } else if case .installFailed = state {
                    failedCapsule
                } else if case .downloadFailed = state {
                    failedCapsule
                } else if case .locked = state {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(state.buttonTitle)
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                } else {
                    Text(state.buttonTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(foreground)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(background, in: Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!state.isActionable)
        .contextMenu {
            if isTransfer, let cancelAction {
                Button(role: .destructive) {
                    cancelAction()
                } label: {
                    Label("取消下载", systemImage: "xmark.circle")
                }
            }
        }
    }

    /// Red failure capsule shared by download and install failures;
    /// tap retries (resume / re-send install).
    private var failedCapsule: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
            Text(state.buttonTitle)
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(Color.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.red.opacity(0.14), in: Capsule())
    }

    /// Probing capsule: shown the instant 更新/安装 is tapped, while
    /// the engine speed-tests routes before the first byte.
    private func preparingCapsule(progress: Double) -> some View {
        let clamped = min(max(progress, 0), 1)
        let text = clamped > 0 ? "\(Int(clamped * 100))% · 测速中" : "测速中…"
        return ProgressCapsuleView(progress: clamped, text: text, width: clamped > 0 ? 122 : 84, height: 30)
    }

    /// Paused capsule: same fill, frozen, with a resume affordance.
    private func pausedCapsule(progress: Double) -> some View {
        let clamped = min(max(progress, 0), 1)
        return ProgressCapsuleView(
            progress: clamped,
            text: "\(Int(clamped * 100))%",
            symbol: "play.fill",
            fillColor: Color.primary.opacity(0.62),
            filledTextColor: Color(uiColor: .systemBackground),
            width: 76,
            height: 30
        )
    }

    /// Install-phase capsule: the host reports no install %, so the
    /// fill is an AltStore-style left→right indeterminate progress:
    /// it only ever grows (fast at first, easing toward a 92% cap)
    /// and never shrinks or oscillates. The old triangle-wave sweep
    /// (0.25→0.75→0.25) visibly ran backwards on every 1s tick.
    /// Ticks once a second via TimelineView; the fill glides
    /// linearly between ticks so motion stays continuous.
    private func installingCapsule(since: Date) -> some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(since))
            ProgressCapsuleView(
                progress: Self.installFill(elapsed: elapsed),
                text: "安装中… \(Format.elapsed(elapsed))",
                width: 118,
                height: 30,
                fillAnimation: .linear(duration: 1.0)
            )
        }
    }

    /// Monotonic indeterminate fill: 0.92·(1−e^(−t/7)). Strictly
    /// increasing for t ≥ 0, bounded by the 92% cap so it never
    /// claims completion before the host result arrives.
    static func installFill(elapsed: TimeInterval) -> Double {
        0.92 * (1 - exp(-max(0, elapsed) / 7))
    }

    /// Download capsule with a liquid fill rising left→right with progress.
    private func fillCapsule(progress: Double) -> some View {
        let clamped = min(max(progress, 0), 1)
        return ProgressCapsuleView(
            progress: clamped,
            text: capsuleText(clamped),
            width: speed > 0 ? 122 : 76,
            height: 30
        )
    }

    private func capsuleText(_ clamped: Double) -> String {
        let pct = "\(Int(clamped * 100))%"
        let speedText = Format.speed(speed)
        return speedText.isEmpty ? pct : "\(pct) · \(speedText)"
    }

    private var foreground: Color {
        state.isActionable ? Color(red: 0.0, green: 0.45, blue: 0.95) : Color.secondary
    }

    private var background: Color {
        state.isActionable
            ? Color(red: 0.88, green: 0.93, blue: 1.0)
            : Color.gray.opacity(0.14)
    }
}

/// Liquid progress capsule whose label stays readable across the
/// fill boundary in both appearances: the base label uses the
/// track-contrasting primary color, and an identical label in the
/// fill-contrasting color is clipped to the filled width. A single
/// threshold-flipped color left white text on the pale track
/// (light mode) and on the dim track (dark mode) unreadable.
struct ProgressCapsuleView: View {
    var progress: Double
    var text: String
    var symbol: String? = nil
    var fillColor: Color = Color(red: 0.0, green: 0.42, blue: 0.47)
    var filledTextColor: Color = .white
    var width: CGFloat? = nil
    var height: CGFloat = 30
    /// How the fill width animates when progress changes. The
    /// installing capsule passes a 1s linear glide matched to its
    /// 1s tick so the fill moves continuously left→right.
    var fillAnimation: Animation = .easeInOut(duration: 0.3)

    private var clamped: Double { min(max(progress, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            let fillWidth = max(height, geo.size.width * clamped)
            ZStack {
                Capsule().fill(Color.primary.opacity(0.14))
                Capsule()
                    .fill(fillColor)
                    .frame(width: fillWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(fillAnimation, value: clamped)
                label(color: .primary, in: geo.size)
                label(color: filledTextColor, in: geo.size)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: fillWidth, height: geo.size.height)
                    }
                    .animation(fillAnimation, value: clamped)
            }
            .clipShape(Capsule())
        }
        .frame(width: width, height: height)
    }

    private func label(color: Color, in size: CGSize) -> some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .frame(width: size.width, height: size.height)
    }
}

/// Layout switch shared by 软件 / 更新 / 下载 (one @AppStorage key = synced).
struct LayoutToggleButton: View {
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue

    var body: some View {
        let layout = CatalogLayout(rawValue: layoutRaw) ?? .banner
        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                layoutRaw = layout.toggled.rawValue
            }
        } label: {
            Image(systemName: layout.symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 42, height: 42)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Sort switch for 软件 + source detail lists （默认 / 最新）, persisted.
struct SortToggleButton: View {
    @AppStorage("sourcebox.sortMode") private var sortRaw: String = CatalogSort.defaultOrder.rawValue

    var body: some View {
        let sort = CatalogSort(rawValue: sortRaw) ?? .defaultOrder
        Menu {
            ForEach([CatalogSort.defaultOrder, CatalogSort.newest], id: \.rawValue) { option in
                Button {
                    sortRaw = option.rawValue
                } label: {
                    if option == sort {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 13, weight: .medium))
                Text(sort.label)
                    .font(.system(size: 14, weight: .medium))
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Combined sort + layout control for the source detail toolbar: one
/// capsule holding a bare sort Menu and a bare layout button split by
/// a hairline. The standalone toggles draw their own capsule/circle,
/// which nested inside the iOS 26 toolbar's shared glass （套娃）; here
/// only this single capsule draws a background.
struct SortLayoutCapsule: View {
    @AppStorage("sourcebox.sortMode") private var sortRaw: String = CatalogSort.defaultOrder.rawValue
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue

    var body: some View {
        let sort = CatalogSort(rawValue: sortRaw) ?? .defaultOrder
        let layout = CatalogLayout(rawValue: layoutRaw) ?? .banner
        HStack(spacing: 0) {
            Menu {
                ForEach([CatalogSort.defaultOrder, CatalogSort.newest], id: \.rawValue) { option in
                    Button {
                        sortRaw = option.rawValue
                    } label: {
                        if option == sort {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 13, weight: .medium))
                    Text(sort.label)
                        .font(.system(size: 14, weight: .medium))
                }
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
                .frame(height: 20)
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                    layoutRaw = layout.toggled.rawValue
                }
            } label: {
                Image(systemName: layout.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 40, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
    }
}

struct BigActionButton: View {
    var title: String
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(enabled ? Color(red: 0.0, green: 0.45, blue: 0.95) : Color.gray, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct EmptyStateView: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .padding(.horizontal, 24)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - UDID store unlock

/// Unlock sheet for UDID self-sign stores. In-app binding: UDID + unlock
/// code are sent to the store's own endpoint (the same request its web
/// unlock page makes), the server reply is shown verbatim, and a successful
/// bind refreshes the source so download URLs come back filled. The UDID
/// can be fetched from the zContainer host automatically; manual entry and
/// the web unlock page stay as fallbacks.
struct UnlockSheet: View {
    @EnvironmentObject private var store: SourceStore
    @Environment(\.dismiss) private var dismiss
    var record: SourceRecord
    @State private var udidText: String = ""
    @State private var codeText: String = ""
    @State private var working = false
    @State private var fetchingUDID = false
    @State private var statusText: String?
    @State private var statusIsError = false

    private var source: AltSource? { store.payloads[record.id] }

    var body: some View {
        NavigationStack {
            Form {
                Section("状态") {
                    Text(store.unlockState(for: record))
                        .font(.subheadline)
                    if let statusText {
                        Text(statusText)
                            .font(.footnote)
                            .foregroundStyle(statusIsError ? Color.red : Color.green)
                    }
                }
                Section("设备 UDID") {
                    TextField("00008110-XXXXXXXXXXXXXXXX", text: $udidText)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    Button {
                        fetchUDIDFromHost()
                    } label: {
                        if fetchingUDID {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在向 zContainer 获取…")
                            }
                        } else {
                            Label("自动获取 UDID（zContainer）", systemImage: "iphone.gen3")
                        }
                    }
                    .disabled(fetchingUDID)
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            udidText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                    }
                    Text("自动获取需要 zContainer 已配对并支持设备信息共享；获取不到时可在 zContainer 配对信息里查看 UDID 手动填入。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("解锁码") {
                    TextField("FK…", text: $codeText)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    if let pay = source?.payURL, let payURL = URL(string: pay) {
                        Link(destination: payURL) {
                            Label("获取卡密", systemImage: "cart")
                        }
                    }
                }
                Section {
                    Button {
                        unlock()
                    } label: {
                        if working {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在解锁…")
                            }
                        } else {
                            Text("解锁并刷新源")
                        }
                    }
                    .disabled(working || udidText.trimmingCharacters(in: .whitespaces).isEmpty || codeText.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("只保存 UDID 并刷新") {
                        store.setUDID(udidText, for: record)
                        dismiss()
                    }
                    .disabled(udidText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let unlock = source?.unlockURL, let url = webUnlockURL(unlock) {
                    Section("网页解锁（备用）") {
                        Link(destination: url) {
                            Label("打开商店解锁页", systemImage: "lock.open")
                        }
                    }
                }
            }
            .navigationTitle("解锁软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                udidText = store.effectiveUDID(for: record) ?? ""
                codeText = record.unlockCode ?? ""
                if udidText.isEmpty {
                    fetchUDIDFromHost()
                }
            }
        }
    }

    /// Web unlock page with UDID/code prefilled (the stores' pages read
    /// these query parameters and run immediately).
    private func webUnlockURL(_ base: String) -> URL? {
        guard var components = URLComponents(string: base) else { return URL(string: base) }
        var items = components.queryItems ?? []
        let udid = udidText.trimmingCharacters(in: .whitespaces)
        let code = codeText.trimmingCharacters(in: .whitespaces)
        if !udid.isEmpty { items.append(URLQueryItem(name: "udid", value: udid)) }
        if !code.isEmpty { items.append(URLQueryItem(name: "code", value: code.uppercased())) }
        components.queryItems = items.isEmpty ? nil : items
        return components.url ?? URL(string: base)
    }

    private func fetchUDIDFromHost() {
        fetchingUDID = true
        Task {
            let result = await ContainerBridge.shared.requestHostDeviceUDID()
            fetchingUDID = false
            switch result {
            case .found(let udid):
                udidText = udid
                statusText = "已自动获取 UDID"
                statusIsError = false
            case .hostTooOld(let version):
                statusText = "请先更新 zContainer 到 2.0.0.9（当前 \(version ?? "旧版本")），更新后即可自动获取 UDID"
                statusIsError = true
            case .unavailable:
                statusText = "未获取到 UDID，请确认 zContainer 已配对，或手动填写"
                statusIsError = true
            }
        }
    }

    private func unlock() {
        working = true
        statusText = nil
        Task {
            let outcome = await store.unlockStore(record: record, udid: udidText, code: codeText)
            working = false
            switch outcome {
            case .bound:
                statusText = "解锁成功，正在刷新源…"
                statusIsError = false
                await store.refreshSource(record.id, force: true)
                statusText = store.unlockState(for: record)
            case .rejected(let message):
                statusText = message
                statusIsError = true
            case .failed(let message):
                statusText = message
                statusIsError = true
            }
        }
    }
}
