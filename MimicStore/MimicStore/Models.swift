import Foundation
import SwiftUI

// MimicStore 0.3.13：桌面 + Dock + 壁纸 + 测试应用 + 编辑模式/文件夹 + 仿 iOS 设置。

enum DesktopMetrics {
    static let columns = 4
    static let rows = 6
    static var slotsPerPage: Int { columns * rows }
    static let dockSlots = 4
}

// MARK: - 测试应用（iPhone 自带应用的占位图标，供后期测试桌面交互）

struct TestApp: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
    let topHex: UInt32
    let bottomHex: UInt32
    var glyphHex: UInt32 = 0xFFFFFF
    var multicolor = false
    /// 包内真实图标文件名（中国区 App Store 图标，SeedIcons/<iconFile>.png）；nil 走系统仿制/字形渲染。
    var iconFile: String?
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum TestAppCatalog {
    /// 顺序即补位顺序：真实应用在前（Dock 优先微信/QQ/抖音/支付宝，Muse 进第一页），系统仿制应用在后。
    static let all: [TestApp] = [
        // 中国区真实应用（图标取自 App Store artwork）
        TestApp(id: "wechat", name: "微信", symbol: "message.fill", topHex: 0x5BE584, bottomHex: 0x12B76A, iconFile: "wechat"),
        TestApp(id: "qq", name: "QQ", symbol: "message.fill", topHex: 0x5E9BFF, bottomHex: 0x0A5CFF, iconFile: "qq"),
        TestApp(id: "douyin", name: "抖音", symbol: "music.note", topHex: 0x2C2C2E, bottomHex: 0x000000, iconFile: "douyin"),
        TestApp(id: "alipay", name: "支付宝", symbol: "creditcard.fill", topHex: 0x3EC6F3, bottomHex: 0x0A84FF, iconFile: "alipay"),
        TestApp(id: "muse", name: "Muse", symbol: "sparkles", topHex: 0x7D5CFF, bottomHex: 0x3D2BD8, iconFile: "muse"),
        TestApp(id: "taobao", name: "淘宝", symbol: "bag.fill", topHex: 0xFF9500, bottomHex: 0xFF5E3A, iconFile: "taobao"),
        TestApp(id: "pinduoduo", name: "拼多多", symbol: "bag.fill", topHex: 0xFF3B30, bottomHex: 0xD70015, iconFile: "pinduoduo"),
        TestApp(id: "jd", name: "京东", symbol: "cart.fill", topHex: 0xFF3B30, bottomHex: 0xC40000, iconFile: "jd"),
        TestApp(id: "meituan", name: "美团", symbol: "takeoutbag.and.cup.and.straw.fill", topHex: 0xFFCC00, bottomHex: 0xFF9500, iconFile: "meituan"),
        TestApp(id: "eleme", name: "饿了么", symbol: "takeoutbag.and.cup.and.straw.fill", topHex: 0x3EC6F3, bottomHex: 0x0A84FF, iconFile: "eleme"),
        TestApp(id: "xiaohongshu", name: "小红书", symbol: "heart.fill", topHex: 0xFF2D55, bottomHex: 0xD70015, iconFile: "xiaohongshu"),
        TestApp(id: "bilibili", name: "哔哩哔哩", symbol: "play.tv.fill", topHex: 0x64D2FF, bottomHex: 0x0A84FF, iconFile: "bilibili"),
        TestApp(id: "weibo", name: "微博", symbol: "eye.fill", topHex: 0xFFCC00, bottomHex: 0xFF9500, iconFile: "weibo"),
        TestApp(id: "kuaishou", name: "快手", symbol: "play.circle.fill", topHex: 0xFF9500, bottomHex: 0xFF5E3A, iconFile: "kuaishou"),
        TestApp(id: "amap", name: "高德地图", symbol: "map.fill", topHex: 0x7ED957, bottomHex: 0x2E9E5B, iconFile: "amap"),
        TestApp(id: "didi", name: "滴滴出行", symbol: "car.fill", topHex: 0xFF9500, bottomHex: 0xFF6B00, iconFile: "didi"),
        TestApp(id: "netease", name: "网易云音乐", symbol: "music.note", topHex: 0xFF3B30, bottomHex: 0xC40000, iconFile: "netease"),
        TestApp(id: "qqmusic", name: "QQ音乐", symbol: "music.note", topHex: 0x5BE584, bottomHex: 0x12B76A, iconFile: "qqmusic"),
        TestApp(id: "iqiyi", name: "爱奇艺", symbol: "play.tv.fill", topHex: 0x5BE584, bottomHex: 0x0DBE4B, iconFile: "iqiyi"),
        TestApp(id: "tencentvideo", name: "腾讯视频", symbol: "play.tv.fill", topHex: 0x3EC6F3, bottomHex: 0x0A5CFF, iconFile: "tencentvideo"),
        TestApp(id: "rail12306", name: "铁路12306", symbol: "tram.fill", topHex: 0x5E9BFF, bottomHex: 0x0A5CFF, iconFile: "rail12306"),
        TestApp(id: "xianyu", name: "闲鱼", symbol: "fish.fill", topHex: 0xFFCC00, bottomHex: 0xFF9500, iconFile: "xianyu"),
        TestApp(id: "doubao", name: "豆包", symbol: "sparkles", topHex: 0x5E9BFF, bottomHex: 0x7D5CFF, iconFile: "doubao"),
        TestApp(id: "dewu", name: "得物", symbol: "bag.fill", topHex: 0x2C2C2E, bottomHex: 0x000000, iconFile: "dewu"),
        // iOS 系统应用（SF Symbols + 官方配色仿制，见 StockIconView）
        TestApp(id: "settings", name: "设置", symbol: "gearshape.fill", topHex: 0xE9E9EE, bottomHex: 0xC7C7CC, glyphHex: 0x636366),
        TestApp(id: "photos", name: "照片", symbol: "photo.fill", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF9500, multicolor: true),
        TestApp(id: "camera", name: "相机", symbol: "camera.fill", topHex: 0xE8E8ED, bottomHex: 0xAEAEB2, glyphHex: 0x3A3A3C),
        TestApp(id: "clock", name: "时钟", symbol: "clock.fill", topHex: 0x2C2C2E, bottomHex: 0x000000),
        TestApp(id: "weather", name: "天气", symbol: "cloud.sun.fill", topHex: 0x4A90D9, bottomHex: 0x1B4F9C, multicolor: true),
        TestApp(id: "maps", name: "地图", symbol: "map.fill", topHex: 0xE8F5E9, bottomHex: 0xC8E6C9, glyphHex: 0x2E9E5B),
        TestApp(id: "notes", name: "备忘录", symbol: "note.text", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFFCC00),
        TestApp(id: "calendar", name: "日历", symbol: "calendar", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF3B30),
        TestApp(id: "reminders", name: "提醒事项", symbol: "list.bullet", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF9500),
        TestApp(id: "files", name: "文件", symbol: "folder.fill", topHex: 0xFFFFFF, bottomHex: 0xE8E8ED, glyphHex: 0x0A84FF),
        TestApp(id: "music", name: "音乐", symbol: "music.note", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFA2D48),
        TestApp(id: "appstore", name: "App Store", symbol: "a.square.fill", topHex: 0x3EC6F3, bottomHex: 0x0A5CFF),
    ]

    static func app(_ id: String) -> TestApp? { all.first { $0.id == id } }
    static func contains(_ id: String) -> Bool { all.contains { $0.id == id } }

    /// 首次种子布局：Dock 4 个真实应用 + 三页（Muse 在第一页首位）。
    static let seedDock = ["wechat", "qq", "douyin", "alipay"]
    static let seedPages: [[String]] = [
        ["muse", "taobao", "pinduoduo", "jd", "meituan", "eleme", "xiaohongshu", "bilibili", "weibo", "kuaishou", "amap", "settings"],
        ["doubao", "netease", "qqmusic", "iqiyi", "tencentvideo", "didi", "rail12306", "xianyu", "dewu", "photos", "camera", "clock"],
        ["weather", "maps", "notes", "calendar", "reminders", "files", "music", "appstore"],
    ]
}

// MARK: - 桌面条目（应用 / 文件夹）与位置

struct DesktopItem: Codable, Identifiable, Equatable {
    var id: String
    var appID: String?
    var folderName: String?
    var folderApps: [String]?

    var isFolder: Bool { folderApps != nil }
    var app: TestApp? { appID.flatMap(TestAppCatalog.app) }
    var displayName: String { isFolder ? (folderName ?? "文件夹") : (app?.name ?? "") }

    static func app(_ appID: String) -> DesktopItem {
        DesktopItem(id: "app:\(appID)", appID: appID)
    }
    static func folder(name: String, apps: [String]) -> DesktopItem {
        DesktopItem(id: "folder:\(UUID().uuidString)", folderName: name, folderApps: apps)
    }
}

/// 桌面槽位（Dock 或某页某格）。
enum DropTarget: Equatable {
    case dock(Int)
    case page(Int, Int)
}

/// 拖拽来源（槽位或文件夹内位置）。
enum DragSource: Equatable {
    case dock(Int)
    case page(Int, Int)
    case folder(String, Int)

    var target: DropTarget? {
        switch self {
        case .dock(let i): return .dock(i)
        case .page(let p, let s): return .page(p, s)
        case .folder: return nil
        }
    }
}

// MARK: - 外观模式

enum AppearanceMode: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - 存储（壁纸 + 槽位布局 + 偏好）

final class DesktopStore: ObservableObject {
    @Published private(set) var wallpaperImage: UIImage?
    /// Dock 槽位（固定 4 格，可空）。
    @Published private(set) var dock: [DesktopItem?] = Array(repeating: nil, count: DesktopMetrics.dockSlots)
    /// 每页 24 格（4×6），空格即自由摆放的间隙。
    @Published private(set) var pages: [[DesktopItem?]] = []
    @Published var appearanceMode: AppearanceMode = .system {
        didSet { UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.appearanceKey) }
    }
    @Published var zoomAnimationEnabled = true {
        didSet { UserDefaults.standard.set(zoomAnimationEnabled, forKey: Self.zoomKey) }
    }

    var pageCount: Int { max(pages.count, 1) }
    var appCount: Int { TestAppCatalog.all.count }

    private var wallpaperURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wallpaper.jpg")
    }

    private static let layoutKeyV2 = "desktopLayout.v2"
    private static let layoutKeyV1 = "testAppsLayout.v1"
    private static let seededKeyV1 = "testAppsSeeded.v1"
    private static let appearanceKey = "appearanceMode.v1"
    private static let zoomKey = "zoomAnimationEnabled.v1"

    private struct SavedLayoutV2: Codable {
        var dock: [DesktopItem?]
        var pages: [[DesktopItem?]]
    }
    private struct SavedLayoutV1: Codable {
        var dock: [String]
        var pages: [[String]]
    }

    init() {
        if let data = try? Data(contentsOf: wallpaperURL) {
            wallpaperImage = UIImage(data: data)
        }
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.appearanceKey),
           let mode = AppearanceMode(rawValue: raw) {
            appearanceMode = mode
        }
        if defaults.object(forKey: Self.zoomKey) != nil {
            zoomAnimationEnabled = defaults.bool(forKey: Self.zoomKey)
        }
        loadLayout()
    }

    // MARK: 布局读写

    private func loadLayout() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.layoutKeyV2),
           let saved = try? JSONDecoder().decode(SavedLayoutV2.self, from: data) {
            dock = Self.normalizedDock(saved.dock.map(Self.sanitized))
            pages = saved.pages.map { Self.normalizedPage($0.map(Self.sanitized)) }
            if pages.isEmpty { pages = [Self.emptyPage()] }
            ensureCatalogApps()
            return
        }
        // v1 迁移：紧凑列表 → 槽位（顺序不变，已下架的旧测试应用丢弃）。
        if defaults.bool(forKey: Self.seededKeyV1),
           let data = defaults.data(forKey: Self.layoutKeyV1),
           let v1 = try? JSONDecoder().decode(SavedLayoutV1.self, from: data) {
            dock = Self.normalizedDock(v1.dock.filter(TestAppCatalog.contains).map { DesktopItem.app($0) })
            pages = v1.pages.map { ids in Self.normalizedPage(ids.filter(TestAppCatalog.contains).map { DesktopItem.app($0) }) }
            if pages.isEmpty { pages = [Self.emptyPage()] }
            ensureCatalogApps()
            return
        }
        applySeed()
    }

    /// 丢弃目录中不存在的应用（旧版测试应用下架后不留空壳格）。
    private static func sanitized(_ item: DesktopItem?) -> DesktopItem? {
        guard let item else { return nil }
        if item.isFolder {
            var folder = item
            folder.folderApps = (item.folderApps ?? []).filter(TestAppCatalog.contains)
            return (folder.folderApps ?? []).isEmpty ? nil : folder
        }
        guard let appID = item.appID, TestAppCatalog.contains(appID) else { return nil }
        return item
    }

    /// 目录中尚未上桌面的应用按目录顺序补位：先填 Dock 空位，再填各页空位（不够则加页）。
    private func ensureCatalogApps() {
        var present = Set<String>()
        for item in dock.compactMap({ $0 }) + pages.flatMap({ $0.compactMap { $0 } }) {
            if let appID = item.appID { present.insert(appID) }
            for appID in item.folderApps ?? [] { present.insert(appID) }
        }
        var changed = false
        for app in TestAppCatalog.all where !present.contains(app.id) {
            if let slot = dock.firstIndex(where: { $0 == nil }) {
                dock[slot] = DesktopItem.app(app.id)
            } else if let page = pages.firstIndex(where: { $0.contains(nil) }),
                      let slot = pages[page].firstIndex(where: { $0 == nil }) {
                pages[page][slot] = DesktopItem.app(app.id)
            } else {
                pages.append(Self.emptyPage())
                pages[pages.count - 1][0] = DesktopItem.app(app.id)
            }
            changed = true
        }
        if changed { save() }
    }

    private func applySeed() {
        dock = Self.normalizedDock(TestAppCatalog.seedDock.map { DesktopItem.app($0) })
        pages = TestAppCatalog.seedPages.map { ids in Self.normalizedPage(ids.map { DesktopItem.app($0) }) }
        save()
    }

    func resetLayout() {
        applySeed()
    }

    func save() {
        // 去掉尾部空页（至少保留一页），与 iOS 一致。
        while pages.count > 1, pages.last?.allSatisfy({ $0 == nil }) == true {
            pages.removeLast()
        }
        let saved = SavedLayoutV2(dock: dock, pages: pages)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.layoutKeyV2)
        }
    }

    private static func emptyPage() -> [DesktopItem?] {
        Array(repeating: nil, count: DesktopMetrics.slotsPerPage)
    }
    private static func normalizedDock(_ items: [DesktopItem?]) -> [DesktopItem?] {
        var result = Array(items.prefix(DesktopMetrics.dockSlots))
        while result.count < DesktopMetrics.dockSlots { result.append(nil) }
        return result
    }
    private static func normalizedPage(_ items: [DesktopItem?]) -> [DesktopItem?] {
        var result = Array(items.prefix(DesktopMetrics.slotsPerPage))
        while result.count < DesktopMetrics.slotsPerPage { result.append(nil) }
        return result
    }

    // MARK: 查询

    func item(at target: DropTarget) -> DesktopItem? {
        switch target {
        case .dock(let i):
            return dock.indices.contains(i) ? dock[i] : nil
        case .page(let p, let s):
            guard pages.indices.contains(p), pages[p].indices.contains(s) else { return nil }
            return pages[p][s]
        }
    }

    func folder(id: String) -> DesktopItem? {
        for item in dock.compactMap({ $0 }) where item.id == id { return item }
        for page in pages {
            for item in page.compactMap({ $0 }) where item.id == id { return item }
        }
        return nil
    }

    func ensurePage(_ index: Int) {
        while pages.count <= index { pages.append(Self.emptyPage()) }
    }

    // MARK: 内部写槽

    private func setItem(_ item: DesktopItem?, at target: DropTarget) {
        switch target {
        case .dock(let i):
            guard dock.indices.contains(i) else { return }
            dock[i] = item
        case .page(let p, let s):
            ensurePage(p)
            guard pages[p].indices.contains(s) else { return }
            pages[p][s] = item
        }
    }

    private func updateFolder(id: String, _ mutate: (inout DesktopItem) -> Void) {
        for i in dock.indices where dock[i]?.id == id {
            var item = dock[i]!; mutate(&item); dock[i] = item; return
        }
        for p in pages.indices {
            for s in pages[p].indices where pages[p][s]?.id == id {
                var item = pages[p][s]!; mutate(&item); pages[p][s] = item; return
            }
        }
    }

    private func folderTarget(id: String) -> DropTarget? {
        for i in dock.indices where dock[i]?.id == id { return .dock(i) }
        for p in pages.indices {
            for s in pages[p].indices where pages[p][s]?.id == id { return .page(p, s) }
        }
        return nil
    }

    /// 把条目从来源摘下。返回摘下后空出的槽位（来源是文件夹且文件夹仍在时为 nil，
    /// 因为空位在文件夹内部）；文件夹被摘空时自动解散并返回其原槽位。
    @discardableResult
    private func detach(_ item: DesktopItem, from source: DragSource) -> DropTarget? {
        switch source {
        case .dock, .page:
            if let target = source.target { setItem(nil, at: target); return target }
            return nil
        case .folder(let folderID, _):
            guard let appID = item.appID else { return nil }
            var dissolvedTarget: DropTarget?
            updateFolder(id: folderID) { folder in
                folder.folderApps?.removeAll { $0 == appID }
            }
            if let folder = folder(id: folderID), (folder.folderApps ?? []).isEmpty {
                dissolvedTarget = folderTarget(id: folderID)
                if let target = dissolvedTarget { setItem(nil, at: target) }
            }
            return dissolvedTarget
        }
    }

    // MARK: 拖放操作

    /// 移动/交换：目标为空则直接落位；目标被占则与来源交换（来源在文件夹内时，
    /// 被占应用换入文件夹；文件夹已解散则落到文件夹原槽位）。
    func move(_ item: DesktopItem, from source: DragSource, to target: DropTarget) {
        if source.target == target { return }
        let occupant = self.item(at: target)
        if occupant?.id == item.id { return }
        let vacated = detach(item, from: source)
        setItem(item, at: target)
        guard let occupant else { save(); return }
        if let vacated {
            setItem(occupant, at: vacated)
        } else if case .folder(let folderID, let index) = source, let occupantApp = occupant.appID {
            updateFolder(id: folderID) { folder in
                var apps = folder.folderApps ?? []
                apps.insert(occupantApp, at: min(index, apps.count))
                folder.folderApps = apps
            }
        }
        save()
    }

    /// 在目标槽位上把两个应用合成文件夹（目标应用在前、拖入应用在后），返回文件夹 id。
    @discardableResult
    func createFolder(at target: DropTarget, targetAppID: String, dragged: DesktopItem, from source: DragSource) -> String? {
        guard let draggedAppID = dragged.appID else { return nil }
        detach(dragged, from: source)
        let folder = DesktopItem.folder(name: "文件夹", apps: [targetAppID, draggedAppID])
        setItem(folder, at: target)
        save()
        return folder.id
    }

    /// 把应用加入已有文件夹。
    func addToFolder(_ item: DesktopItem, from source: DragSource, folderID: String) {
        guard let appID = item.appID else { return }
        if case .folder(let sourceFolder, _) = source, sourceFolder == folderID { return }
        detach(item, from: source)
        updateFolder(id: folderID) { folder in
            if !(folder.folderApps ?? []).contains(appID) {
                folder.folderApps = (folder.folderApps ?? []) + [appID]
            }
        }
        save()
    }

    /// 文件夹内重排。
    func reorderInFolder(folderID: String, from: Int, to: Int) {
        updateFolder(id: folderID) { folder in
            var apps = folder.folderApps ?? []
            guard apps.indices.contains(from) else { return }
            let moved = apps.remove(at: from)
            apps.insert(moved, at: min(max(to, 0), apps.count))
            folder.folderApps = apps
        }
        save()
    }

    func renameFolder(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateFolder(id: id) { $0.folderName = trimmed.isEmpty ? "文件夹" : trimmed }
        save()
    }

    // MARK: 壁纸与存储信息

    func setWallpaper(_ image: UIImage) {
        wallpaperImage = image
        if let data = image.jpegData(compressionQuality: 0.9) {
            try? data.write(to: wallpaperURL, options: .atomic)
        }
    }

    func restoreDefaultWallpaper() {
        wallpaperImage = nil
        try? FileManager.default.removeItem(at: wallpaperURL)
    }

    var wallpaperFileSize: Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: wallpaperURL.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    var documentsSize: Int64 {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let enumerator = FileManager.default.enumerator(at: docs, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
