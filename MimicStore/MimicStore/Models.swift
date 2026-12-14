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
        } else {
            items = [
                DesktopItem(id: Self.settingsID, name: "设置", symbol: "gearshape.fill", location: .dock(slot: 0))
            ]
            saveLayout()
        }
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
