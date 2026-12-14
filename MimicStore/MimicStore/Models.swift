import Foundation
import SwiftUI

// MARK: - 桌面模型

/// 图标在桌面上的位置：Dock 槽位，或网格（页 / 列 / 行）。网格是稀疏的，允许空格。
enum ItemLocation: Codable, Equatable {
    case dock(slot: Int)
    case grid(page: Int, col: Int, row: Int)
}

/// 桌面上的一个应用条目。后续接入真实应用时，只需往 items 里加条目。
struct DesktopItem: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    /// SF Symbol 名（占位图标；真实应用后续用其自身图标）。
    var symbol: String
    var location: ItemLocation
}

enum DesktopMetrics {
    static let columns = 4
    static let rows = 6
    static let dockSlots = 4
}

// MARK: - 存储

final class DesktopStore: ObservableObject {
    @Published private(set) var items: [DesktopItem] = []
    @Published private(set) var wallpaperImage: UIImage?

    static let settingsID = "settings"

    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var layoutURL: URL { documentsURL.appendingPathComponent("desktop-layout.json") }
    private var wallpaperURL: URL { documentsURL.appendingPathComponent("wallpaper.jpg") }

    init() {
        loadLayout()
        loadWallpaper()
    }

    /// 页数：最后一页有图标的页之后再留一页空白（至少 2 页）。
    var pageCount: Int {
        let maxPage = items.compactMap { item -> Int? in
            if case .grid(let page, _, _) = item.location { return page }
            return nil
        }.max() ?? -1
        return max(2, maxPage + 2)
    }

    func item(at location: ItemLocation) -> DesktopItem? {
        items.first { $0.location == location }
    }

    /// 把条目移动到目标位置；目标被占时互换。
    func move(itemID: String, to target: ItemLocation) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let origin = items[idx].location
        guard origin != target else { return }
        if let occupantIdx = items.firstIndex(where: { $0.location == target }) {
            items[occupantIdx].location = origin
        }
        items[idx].location = target
        saveLayout()
    }

    /// Dock 里的条目，按槽位排序（渲染时按数量居中，如 iOS）。
    var dockItems: [DesktopItem] {
        items.filter { if case .dock = $0.location { return true }; return false }
            .sorted { a, b in
                guard case .dock(let sa) = a.location, case .dock(let sb) = b.location else { return false }
                return sa < sb
            }
    }

    /// 把条目插入 Dock 的第 insertion 个位置（0...count），其余依次后移并重排槽位；
    /// Dock 已满（4 个）且条目来自网格时，与插入位置的条目互换。
    func moveToDock(itemID: String, insertion: Int) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let origin = items[idx].location
        var dock = dockItems
        let wasInDock = dock.contains { $0.id == itemID }
        if !wasInDock && dock.count >= DesktopMetrics.dockSlots {
            let swapIdx = min(max(insertion, 0), dock.count - 1)
            let occupant = dock[swapIdx]
            if let oIdx = items.firstIndex(where: { $0.id == occupant.id }) {
                items[oIdx].location = origin
            }
            items[idx].location = .dock(slot: swapIdx)
            saveLayout()
            return
        }
        dock.removeAll { $0.id == itemID }
        let clamped = min(max(insertion, 0), dock.count)
        dock.insert(items[idx], at: clamped)
        for (slot, item) in dock.enumerated() {
            if let i = items.firstIndex(where: { $0.id == item.id }) {
                items[i].location = .dock(slot: slot)
            }
        }
        saveLayout()
    }

    // MARK: 壁纸

    func setWallpaper(data: Data) {
        guard let image = UIImage(data: data) else { return }
        if let jpeg = image.jpegData(compressionQuality: 0.9) {
            try? jpeg.write(to: wallpaperURL, options: .atomic)
        }
        wallpaperImage = image
    }

    func resetWallpaper() {
        try? FileManager.default.removeItem(at: wallpaperURL)
        wallpaperImage = nil
    }

    // MARK: 持久化

    private func loadLayout() {
        if let data = try? Data(contentsOf: layoutURL),
           let decoded = try? JSONDecoder().decode([DesktopItem].self, from: data),
           !decoded.isEmpty {
            items = decoded
            ensureSettingsOnGridOnce()
        } else {
            items = [
                DesktopItem(id: Self.settingsID, name: "设置", symbol: "gearshape.fill", location: .grid(page: 0, col: 0, row: 0))
            ]
            UserDefaults.standard.set(true, forKey: Self.settingsGridMigrationKey)
            saveLayout()
        }
    }

    private static let settingsGridMigrationKey = "settingsGridMigrationV2"

    /// 0.3.0 把「设置」放在 Dock 里；新桌面与 ZC 一致，设置是网格上的桌面图标。
    /// 一次性迁移（带版本号标记）：旧存档里设置若在 Dock（或缺失），迁到网格
    /// 第一个空格；迁移后用户再把设置拖进 Dock 不会被反复纠正。
    private func ensureSettingsOnGridOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.settingsGridMigrationKey) else { return }
        defaults.set(true, forKey: Self.settingsGridMigrationKey)
        if let idx = items.firstIndex(where: { $0.id == Self.settingsID }) {
            guard case .dock = items[idx].location else { return }
            items[idx].location = firstFreeGridCell()
        } else {
            items.append(DesktopItem(id: Self.settingsID, name: "设置", symbol: "gearshape.fill", location: firstFreeGridCell()))
        }
        saveLayout()
    }

    private func firstFreeGridCell() -> ItemLocation {
        let occupied = Set(items.compactMap { item -> String? in
            if case .grid(let p, let c, let r) = item.location { return "\(p)-\(c)-\(r)" }
            return nil
        })
        for page in 0..<8 {
            for row in 0..<DesktopMetrics.rows {
                for col in 0..<DesktopMetrics.columns {
                    if !occupied.contains("\(page)-\(col)-\(row)") {
                        return .grid(page: page, col: col, row: row)
                    }
                }
            }
        }
        return .grid(page: 0, col: 0, row: 0)
    }

    private func saveLayout() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: layoutURL, options: .atomic)
        }
    }

    private func loadWallpaper() {
        if let data = try? Data(contentsOf: wallpaperURL) {
            wallpaperImage = UIImage(data: data)
        }
    }
}
