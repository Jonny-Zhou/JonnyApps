import ImageIO
import SwiftUI
import UIKit

// MARK: - Icon pipeline (memory + disk cache, downsampled, deduplicated)

/// Shared icon loader. AsyncImage re-downloaded and full-size-decoded every
/// icon on every list pass; with 20k-app sources that is the scroll killer.
/// This cache: NSCache in memory, downsampled JPEGs on disk (bounded,
/// oldest-first trim), one in-flight task per URL+size, GitHub mirror
/// fallback for github-hosted icons.
final class IconCache: @unchecked Sendable {
    static let shared = IconCache()

    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let diskLimitBytes: Int64 = 150 * 1024 * 1024

    private init() {
        memory.countLimit = 600
        memory.totalCostLimit = 64 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 20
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

    private func cacheKey(url: String, pixelSize: Int) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (url + "@" + String(pixelSize)).utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    func image(for urlString: String, pointSize: CGFloat) async -> UIImage? {
        let pixelSize = max(48, Int(pointSize * 3))
        let key = cacheKey(url: urlString, pixelSize: pixelSize)
        if let hit = memory.object(forKey: key as NSString) {
            return hit
        }
        let task = claimTask(key: key, urlString: urlString, pixelSize: pixelSize)
        let result = await task.value
        releaseTask(key: key)
        return result
    }

    // NSLock is unavailable from async contexts; claim/release stay sync.
    private func claimTask(key: String, urlString: String, pixelSize: Int) -> Task<UIImage?, Never> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = inFlight[key] {
            return existing
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.load(urlString: urlString, key: key, pixelSize: pixelSize)
        }
        inFlight[key] = task
        return task
    }

    private func releaseTask(key: String) {
        lock.lock()
        inFlight[key] = nil
        lock.unlock()
    }

    private func load(urlString: String, key: String, pixelSize: Int) async -> UIImage? {
        let diskURL = diskRoot.appending(path: key + ".jpg", directoryHint: .notDirectory)
        if let data = try? Data(contentsOf: diskURL), let image = UIImage(data: data) {
            memory.setObject(image, forKey: key as NSString, cost: pixelSize * pixelSize * 4)
            return image
        }
        guard let url = URL(string: urlString) else { return nil }
        for candidate in candidateURLs(for: url) {
            guard let (data, response) = try? await session.data(from: candidate),
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let image = downsample(data: data, maxPixel: pixelSize) else { continue }
            memory.setObject(image, forKey: key as NSString, cost: pixelSize * pixelSize * 4)
            if let jpeg = image.jpegData(compressionQuality: 0.85) {
                try? jpeg.write(to: diskURL, options: [.atomic])
            }
            return image
        }
        return nil
    }

    private func candidateURLs(for url: URL) -> [URL] {
        var urls = [url]
        let host = url.host?.lowercased() ?? ""
        if host == "raw.githubusercontent.com" || host == "github.com" {
            for mirror in ["https://gh-proxy.com/", "https://ghfast.top/"] {
                if let mirrored = URL(string: mirror + url.absoluteString) {
                    urls.append(mirrored)
                }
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
            image = nil
            guard let iconURL else { return }
            image = await IconCache.shared.image(for: iconURL, pointSize: size)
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
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if case .downloading(let progress) = state {
                    fillCapsule(progress: progress)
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
    }

    /// Download capsule with a liquid fill rising left→right with progress.
    private func fillCapsule(progress: Double) -> some View {
        let clamped = min(max(progress, 0), 1)
        return ZStack {
            Capsule().fill(Color.gray.opacity(0.16))
            GeometryReader { geo in
                Capsule()
                    .fill(Color(red: 0.0, green: 0.48, blue: 0.52).opacity(0.85))
                    .frame(width: max(10, geo.size.width * clamped))
                    .animation(.easeInOut(duration: 0.3), value: clamped)
            }
            .clipShape(Capsule())
            Text("\(Int(clamped * 100))%")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(clamped > 0.45 ? Color.white : Color(red: 0.0, green: 0.48, blue: 0.52))
        }
        .frame(width: 76, height: 30)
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

/// Unlock sheet for UDID self-sign stores: enter UDID, open the store's
/// unlock page (card code binds the UDID server-side), then refresh so
/// download URLs come back filled.
struct UnlockSheet: View {
    @EnvironmentObject private var store: SourceStore
    @Environment(\.dismiss) private var dismiss
    var record: SourceRecord
    @State private var udidText: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("设备 UDID") {
                    TextField("00008110-XXXXXXXXXXXXXXXX", text: $udidText)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    Text("UDID 可在 zContainer 配对信息或电脑端爱思助手里查看。解锁后源会按此 UDID 返回可下载地址。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let unlock = store.payloads[record.id]?.unlockURL, let url = URL(string: unlock) {
                    Section("解锁") {
                        Link(destination: url) {
                            Label("打开解锁页（输入卡密绑定 UDID）", systemImage: "lock.open")
                        }
                        if let pay = store.payloads[record.id]?.payURL, let payURL = URL(string: pay) {
                            Link(destination: payURL) {
                                Label("获取卡密", systemImage: "cart")
                            }
                        }
                    }
                }
                Section {
                    Button("保存 UDID 并刷新源") {
                        store.setUDID(udidText, for: record)
                        dismiss()
                    }
                    .disabled(udidText.trimmingCharacters(in: .whitespaces).isEmpty)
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
            }
        }
    }
}
