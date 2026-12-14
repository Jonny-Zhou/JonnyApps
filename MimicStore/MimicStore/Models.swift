import Foundation
import SwiftUI

// MimicStore 0.3.14：桌面 + Dock + 壁纸 + 测试应用 + 编辑模式/文件夹 + 仿 iOS 设置。
// 桌面操作遵循 iOS（ZC 为实现参照）：长按菜单进编辑、编辑内拖拽重排、
// 重叠建文件夹、减号徽章移除、大文件夹尺寸。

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

/// 文件夹尺寸（与 ZC HomeFolderSize 的 iPhone 可选集一致：1×1 / 2×2 / 4×2 / 4×4）。
enum FolderSize: String, Codable, CaseIterable, Equatable {
    case oneByOne = "1x1"
    case twoByTwo = "2x2"
    case fourByTwo = "4x2"
    case fourByFour = "4x4"

    var span: (columns: Int, rows: Int) {
        switch self {
        case .oneByOne: return (1, 1)
        case .twoByTwo: return (2, 2)
        case .fourByTwo: return (4, 2)
        case .fourByFour: return (4, 4)
        }
    }
    var title: String { "\(span.columns)×\(span.rows)" }
    var isBig: Bool { self != .oneByOne }
}

struct DesktopItem: Codable, Identifiable, Equatable {
    var id: String
    var appID: String?
    var folderName: String?
    var folderApps: [String]?
    var folderSize: FolderSize?

    var isFolder: Bool { folderApps != nil }
    var app: TestApp? { appID.flatMap(TestAppCatalog.app) }
    var displayName: String { isFolder ? (folderName ?? "文件夹") : (app?.name ?? "") }
    /// 占用的格子跨度（应用恒为 1×1）。
    var span: (columns: Int, rows: Int) { isFolder ? (folderSize ?? .oneByOne).span : (1, 1) }
    var isBigFolder: Bool { isFolder && (folderSize ?? .oneByOne).isBig }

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
    /// 被用户从主屏幕移除的应用（减号徽章/菜单移除），补位时跳过，可从「编辑」菜单重新添加。
    @Published private(set) var removedAppIDs: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(removedAppIDs), forKey: Self.removedKey) }
    }
    var removedApps: [TestApp] { TestAppCatalog.all.filter { removedAppIDs.contains($0.id) } }

    private var wallpaperURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wallpaper.jpg")
    }

    private static let layoutKeyV2 = "desktopLayout.v2"
    private static let layoutKeyV1 = "testAppsLayout.v1"
    private static let seededKeyV1 = "testAppsSeeded.v1"
    private static let appearanceKey = "appearanceMode.v1"
    private static let zoomKey = "zoomAnimationEnabled.v1"
    private static let removedKey = "removedApps.v1"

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
        removedAppIDs = Set(defaults.stringArray(forKey: Self.removedKey) ?? [])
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
        for app in TestAppCatalog.all where !present.contains(app.id) && !removedAppIDs.contains(app.id) {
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
        removedAppIDs = []
        applySeed()
    }

    func save() {
        // 空文件夹不留壳；去掉尾部空页（至少保留一页），与 iOS 一致。
        func clean(_ item: DesktopItem?) -> DesktopItem? {
            guard let item, item.isFolder, (item.folderApps ?? []).isEmpty else { return item }
            return nil
        }
        dock = dock.map(clean)
        pages = pages.map { $0.map(clean) }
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

    // MARK: 占用与预览重排（ZC/iOS 式：拖动中图标让位，落点即预览）

    /// 一份可渲染的布局快照（拖动预览或已提交布局）。
    struct LayoutPreview: Equatable {
        var dock: [DesktopItem?]
        var pages: [[DesktopItem?]]
    }

    var currentPreview: LayoutPreview { LayoutPreview(dock: dock, pages: pages) }

    /// 某页某格被哪个条目覆盖（大文件夹锚点覆盖其跨度内的格子）。
    static func coveringItem(in pages: [[DesktopItem?]], page: Int, slot: Int) -> DesktopItem? {
        guard pages.indices.contains(page) else { return nil }
        let column = slot % DesktopMetrics.columns
        let row = slot / DesktopMetrics.columns
        for (index, item) in pages[page].enumerated() {
            guard let item else { continue }
            let anchorColumn = index % DesktopMetrics.columns
            let anchorRow = index / DesktopMetrics.columns
            let span = item.span
            if column >= anchorColumn, column < anchorColumn + span.columns,
               row >= anchorRow, row < anchorRow + span.rows {
                return item
            }
        }
        return nil
    }

    func coveringItem(page: Int, slot: Int) -> DesktopItem? {
        Self.coveringItem(in: pages, page: page, slot: slot)
    }

    /// 条目当前所在槽位（锚点）。
    func slot(of item: DesktopItem) -> DropTarget? {
        for i in dock.indices where dock[i]?.id == item.id { return .dock(i) }
        for p in pages.indices {
            for s in pages[p].indices where pages[p][s]?.id == item.id { return .page(p, s) }
        }
        return nil
    }

    /// 把锚点钳制到跨度能放进网格的位置。
    static func clampedAnchor(slot: Int, span: (columns: Int, rows: Int)) -> Int {
        let column = min(slot % DesktopMetrics.columns, DesktopMetrics.columns - span.columns)
        let row = min(slot / DesktopMetrics.columns, DesktopMetrics.rows - span.rows)
        return max(row, 0) * DesktopMetrics.columns + max(column, 0)
    }

    /// 跨度区域是否全空（锚点格本身可为 nil）。
    static func spanIsFree(in pages: [[DesktopItem?]], page: Int, anchor: Int, span: (columns: Int, rows: Int)) -> Bool {
        guard pages.indices.contains(page) else { return false }
        let anchorColumn = anchor % DesktopMetrics.columns
        let anchorRow = anchor / DesktopMetrics.columns
        for row in anchorRow..<(anchorRow + span.rows) {
            for column in anchorColumn..<(anchorColumn + span.columns) {
                if coveringItem(in: pages, page: page, slot: row * DesktopMetrics.columns + column) != nil {
                    return false
                }
            }
        }
        return true
    }

    /// 从预览中摘下条目（桌面槽位或文件夹内）。文件夹剩 1 个应用时还原为应用图标，
    /// 摘空时删除文件夹（与 iOS 一致）。
    static func removing(_ items: [DesktopItem], from preview: LayoutPreview) -> LayoutPreview {
        var result = preview
        let ids = Set(items.map(\.id))
        let appIDs = Set(items.compactMap(\.appID))
        for i in result.dock.indices where result.dock[i].map({ ids.contains($0.id) }) == true {
            result.dock[i] = nil
        }
        for p in result.pages.indices {
            for s in result.pages[p].indices where result.pages[p][s].map({ ids.contains($0.id) }) == true {
                result.pages[p][s] = nil
            }
        }
        func cleanFolder(_ item: DesktopItem?) -> DesktopItem? {
            guard var item, item.isFolder else { return item }
            item.folderApps = (item.folderApps ?? []).filter { !appIDs.contains($0) }
            let apps = item.folderApps ?? []
            if apps.isEmpty { return nil }
            if apps.count == 1 { return DesktopItem.app(apps[0]) }
            return item
        }
        result.dock = result.dock.map(cleanFolder)
        result.pages = result.pages.map { $0.map(cleanFolder) }
        return result
    }

    /// 把条目链式插入目标槽位：被占的 1×1 图标逐个后移让位（跨页顺延）；
    /// 大文件夹被挡时尝试与首个插入条目的原锚点整块交换；Dock 满且条目
    /// 来自页面时拒绝（返回 nil，预览保持原样）。
    static func inserting(_ items: [DesktopItem], at target: DropTarget, into preview: LayoutPreview,
                          origins: [DropTarget?]) -> LayoutPreview? {
        var result = preview
        switch target {
        case .dock(let index):
            let dockCount = result.dock.compactMap { $0 }.count
            let fromDock = origins.contains { if case .dock = $0 { return true }; return false }
            guard dockCount + items.count <= DesktopMetrics.dockSlots || fromDock else { return nil }
            var slot = min(index, DesktopMetrics.dockSlots - 1)
            for item in items {
                var displaced: DesktopItem? = item
                var cursor = slot
                while let current = displaced {
                    guard cursor < DesktopMetrics.dockSlots else { return nil }
                    displaced = result.dock[cursor]
                    result.dock[cursor] = current
                    cursor += 1
                }
                slot += 1
            }
            return result
        case .page(let page, let slot):
            while result.pages.count <= page { result.pages.append(emptyPage()) }
            var anchor = slot
            for (offset, item) in items.enumerated() {
                let span = item.span
                if span.columns > 1 || span.rows > 1 {
                    let clamped = clampedAnchor(slot: anchor, span: span)
                    if spanIsFree(in: result.pages, page: page, anchor: clamped, span: span) {
                        result.pages[page][clamped] = item
                    } else if offset == 0,
                              let blocker = coveringItem(in: result.pages, page: page, slot: clamped),
                              blocker.span == (1, 1),
                              let origin = origins.first ?? nil, case .page(let originPage, let originSlot) = origin,
                              spanIsFree(in: result.pages, page: originPage, anchor: originSlot, span: (1, 1)) {
                        // 整块交换：挡路的单个图标去大文件夹的原锚点。
                        if let blockerSlot = result.pages[page].firstIndex(where: { $0?.id == blocker.id }) {
                            result.pages[page][blockerSlot] = nil
                        }
                        result.pages[page][clamped] = item
                        result.pages[originPage][originSlot] = blocker
                    } else {
                        return nil
                    }
                    anchor = clamped + span.columns
                    continue
                }
                // 1×1：链式后移。
                var displaced: DesktopItem? = item
                var cursorPage = page
                var cursor = anchor
                while let current = displaced {
                    if cursor >= DesktopMetrics.slotsPerPage {
                        cursorPage += 1
                        cursor = 0
                        while result.pages.count <= cursorPage { result.pages.append(emptyPage()) }
                    }
                    if let cover = coveringItem(in: result.pages, page: cursorPage, slot: cursor), cover.isBigFolder {
                        return nil
                    }
                    displaced = result.pages[cursorPage][cursor]
                    result.pages[cursorPage][cursor] = current
                    cursor += 1
                }
                anchor += 1
            }
            return result
        }
    }

    /// 拖动预览：摘下条目（含同行加入的 extras）再插入目标。
    func previewMoving(item: DesktopItem, extras: [DesktopItem], to target: DropTarget) -> LayoutPreview? {
        let items = [item] + extras
        let origins = items.map { slot(of: $0) }
        let base = Self.removing(items, from: currentPreview)
        return Self.inserting(items, at: target, into: base, origins: origins)
    }

    /// 文件夹内拖动预览：把条目插入文件夹的指定下标（已在文件夹内则重排）。
    func previewMovingIntoFolder(item: DesktopItem, extras: [DesktopItem], folderID: String, index: Int) -> LayoutPreview? {
        let items = [item] + extras
        let appIDs = items.compactMap(\.appID)
        guard !appIDs.isEmpty else { return nil }
        // 主条目已在目标文件夹内时只做重排，不能走 removing（会把 2 应用文件夹解散）。
        let folderAppsNow = folder(id: folderID)?.folderApps ?? []
        let mainInFolder = item.appID.map { folderAppsNow.contains($0) } ?? false
        let toRemove = mainInFolder ? extras : items
        var result = Self.removing(toRemove, from: currentPreview)
        var done = false
        func insert(_ slotItem: DesktopItem?) -> DesktopItem? {
            guard var folder = slotItem, folder.id == folderID, folder.isFolder else { return slotItem }
            var apps = (folder.folderApps ?? []).filter { !appIDs.contains($0) }
            var at = min(max(index, 0), apps.count)
            if mainInFolder, let draggedID = item.appID,
               let oldIndex = (folder.folderApps ?? []).firstIndex(of: draggedID), oldIndex < at {
                at -= 1
            }
            apps.insert(contentsOf: appIDs, at: max(at, 0))
            folder.folderApps = apps
            done = true
            return folder
        }
        result.dock = result.dock.map(insert)
        result.pages = result.pages.map { $0.map(insert) }
        return done ? result : nil
    }

    /// 提交预览为正式布局。
    func commit(_ preview: LayoutPreview) {
        dock = Self.normalizedDock(preview.dock)
        pages = preview.pages.map { Self.normalizedPage($0) }
        if pages.isEmpty { pages = [Self.emptyPage()] }
        save()
    }

    /// 合并落点：把拖入应用（及 extras）放进目标图标——目标是文件夹则加入，
    /// 是应用则在该槽位新建文件夹（目标在前）并返回文件夹 id。
    @discardableResult
    func mergeCommit(dragged: DesktopItem, extras: [DesktopItem], into target: DesktopItem) -> String? {
        let items = [dragged] + extras
        let appIDs = items.compactMap(\.appID)
        guard !appIDs.isEmpty, !dragged.isFolder else { return nil }
        var result = Self.removing(items, from: currentPreview)
        if target.isFolder {
            var done = false
            func add(_ slotItem: DesktopItem?) -> DesktopItem? {
                guard var folder = slotItem, folder.id == target.id, folder.isFolder else { return slotItem }
                folder.folderApps = (folder.folderApps ?? []) + appIDs.filter { !(folder.folderApps ?? []).contains($0) }
                done = true
                return folder
            }
            result.dock = result.dock.map(add)
            result.pages = result.pages.map { $0.map(add) }
            guard done else { return nil }
            commit(result)
            return target.id
        }
        guard let targetAppID = target.appID else { return nil }
        let folder = DesktopItem.folder(name: "文件夹", apps: [targetAppID] + appIDs)
        var replaced = false
        func swap(_ slotItem: DesktopItem?) -> DesktopItem? {
            guard slotItem?.id == target.id else { return slotItem }
            replaced = true
            return folder
        }
        result.dock = result.dock.map(swap)
        result.pages = result.pages.map { $0.map(swap) }
        guard replaced else { return nil }
        commit(result)
        return folder.id
    }

    // MARK: 移除 / 添加 / 文件夹尺寸

    /// 从主屏幕移除应用（减号徽章/菜单）：桌面与文件夹内都摘下，并记入移除名单。
    func removeFromDesktop(_ item: DesktopItem) {
        guard let appID = item.appID else { return }
        commit(Self.removing([item], from: currentPreview))
        removedAppIDs.insert(appID)
    }

    /// 把已移除的应用放回桌面：优先当前页空位，否则依次找空位，不够加页。
    func addToDesktop(appID: String, preferredPage: Int) {
        guard TestAppCatalog.contains(appID) else { return }
        removedAppIDs.remove(appID)
        let item = DesktopItem.app(appID)
        let order = [preferredPage] + pages.indices.filter { $0 != preferredPage }
        for page in order where pages.indices.contains(page) {
            for slot in 0..<DesktopMetrics.slotsPerPage
            where Self.coveringItem(in: pages, page: page, slot: slot) == nil {
                pages[page][slot] = item
                save()
                return
            }
        }
        pages.append(Self.emptyPage())
        pages[pages.count - 1][0] = item
        save()
    }

    /// 给文件夹换尺寸：锚点尽量不动（放不下则左上钳制），被新跨度盖住的
    /// 图标顺延到后面的空位。
    func setFolderSize(id: String, size: FolderSize) {
        guard let folder = folder(id: id), folder.isFolder,
              let target = slot(of: folder), case .page(let page, let slot) = target else { return }
        var result = currentPreview
        result.pages[page][slot] = nil
        let anchor = Self.clampedAnchor(slot: slot, span: size.span)
        var displaced: [DesktopItem] = []
        let anchorColumn = anchor % DesktopMetrics.columns
        let anchorRow = anchor / DesktopMetrics.columns
        for row in anchorRow..<(anchorRow + size.span.rows) {
            for column in anchorColumn..<(anchorColumn + size.span.columns) {
                let s = row * DesktopMetrics.columns + column
                if let cover = Self.coveringItem(in: result.pages, page: page, slot: s),
                   !displaced.contains(where: { $0.id == cover.id }) {
                    displaced.append(cover)
                }
            }
        }
        result = Self.removing(displaced, from: result)
        var resized = folder
        resized.folderSize = size
        result.pages[page][anchor] = resized
        for item in displaced {
            var placed = false
            for p in page..<result.pages.count where !placed {
                for s in 0..<DesktopMetrics.slotsPerPage
                where Self.spanIsFree(in: result.pages, page: p, anchor: Self.clampedAnchor(slot: s, span: item.span), span: item.span) {
                    result.pages[p][Self.clampedAnchor(slot: s, span: item.span)] = item
                    placed = true
                    break
                }
            }
            if !placed {
                result.pages.append(Self.emptyPage())
                result.pages[result.pages.count - 1][0] = item
            }
        }
        commit(result)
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
