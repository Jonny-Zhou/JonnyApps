import Foundation
import SwiftUI

// MimicStore 0.3.12：桌面 + Dock + 壁纸 + 内置测试应用图标（点按打开占位窗口）。

enum DesktopMetrics {
    static let columns = 4
    static let rows = 6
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
    static let all: [TestApp] = [
        TestApp(id: "phone", name: "电话", symbol: "phone.fill", topHex: 0x5BE584, bottomHex: 0x12B76A),
        TestApp(id: "safari", name: "Safari", symbol: "safari.fill", topHex: 0x3EC6F3, bottomHex: 0x0A84FF),
        TestApp(id: "messages", name: "信息", symbol: "message.fill", topHex: 0x5BE584, bottomHex: 0x0DBE4B),
        TestApp(id: "music", name: "音乐", symbol: "music.note", topHex: 0xFC5C7D, bottomHex: 0xFA2D48),
        TestApp(id: "photos", name: "照片", symbol: "photo.fill", topHex: 0xFFFFFF, bottomHex: 0xE8E8ED, glyphHex: 0xFF9500, multicolor: true),
        TestApp(id: "camera", name: "相机", symbol: "camera.fill", topHex: 0xE8E8ED, bottomHex: 0xAEAEB2, glyphHex: 0x1C1C1E),
        TestApp(id: "clock", name: "时钟", symbol: "clock.fill", topHex: 0x2C2C2E, bottomHex: 0x000000),
        TestApp(id: "weather", name: "天气", symbol: "cloud.sun.fill", topHex: 0x3A7BD5, bottomHex: 0x1B4F9C, multicolor: true),
        TestApp(id: "maps", name: "地图", symbol: "map.fill", topHex: 0x7ED957, bottomHex: 0x2E9E5B),
        TestApp(id: "notes", name: "备忘录", symbol: "note.text", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFFCC00),
        TestApp(id: "mail", name: "邮件", symbol: "envelope.fill", topHex: 0x5E9BFF, bottomHex: 0x0A5CFF),
        TestApp(id: "settings", name: "设置", symbol: "gearshape.fill", topHex: 0xD1D1D6, bottomHex: 0x8E8E93, glyphHex: 0x3A3A3C),
        TestApp(id: "calendar", name: "日历", symbol: "calendar", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF3B30),
        TestApp(id: "reminders", name: "提醒事项", symbol: "list.bullet", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF9500),
        TestApp(id: "health", name: "健康", symbol: "heart.fill", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF2D55),
        TestApp(id: "wallet", name: "钱包", symbol: "wallet.pass.fill", topHex: 0x2C2C2E, bottomHex: 0x000000),
        TestApp(id: "files", name: "文件", symbol: "folder.fill", topHex: 0xFFFFFF, bottomHex: 0xE8E8ED, glyphHex: 0x0A84FF),
        TestApp(id: "compass", name: "指南针", symbol: "location.north.circle.fill", topHex: 0x2C2C2E, bottomHex: 0x000000),
        TestApp(id: "voicememos", name: "语音备忘录", symbol: "waveform", topHex: 0xFFFFFF, bottomHex: 0xF2F2F7, glyphHex: 0xFF3B30),
        TestApp(id: "findmy", name: "查找", symbol: "location.fill", topHex: 0x34C759, bottomHex: 0x248A3D),
    ]

    static func app(_ id: String) -> TestApp? { all.first { $0.id == id } }

    /// 首次种子布局：Dock 4 个 + 第一页 12 个 + 第二页 4 个。
    static let seedDock = ["phone", "safari", "messages", "music"]
    static let seedPages: [[String]] = [
        ["photos", "camera", "clock", "weather", "maps", "notes", "mail", "settings", "calendar", "reminders", "health", "wallet"],
        ["files", "compass", "voicememos", "findmy"],
    ]
}

// MARK: - 存储（壁纸 + 测试应用布局）

final class DesktopStore: ObservableObject {
    @Published private(set) var wallpaperImage: UIImage?
    @Published private(set) var dockApps: [TestApp] = []
    @Published private(set) var pageApps: [[TestApp]] = []

    var pageCount: Int { max(pageApps.count, 1) }

    private var wallpaperURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wallpaper.jpg")
    }

    private static let seededKey = "testAppsSeeded.v1"
    private static let layoutKey = "testAppsLayout.v1"

    private struct SavedLayout: Codable {
        var dock: [String]
        var pages: [[String]]
    }

    init() {
        // 沿用旧版存下的自定义壁纸（若有）；没有则用内置默认壁纸。
        if let data = try? Data(contentsOf: wallpaperURL) {
            wallpaperImage = UIImage(data: data)
        }
        loadTestApps()
    }

    /// 测试应用只种子一次：首次写入布局并置标志，之后按存下的布局恢复。
    private func loadTestApps() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.seededKey),
           let data = defaults.data(forKey: Self.layoutKey),
           let saved = try? JSONDecoder().decode(SavedLayout.self, from: data) {
            dockApps = saved.dock.compactMap(TestAppCatalog.app)
            pageApps = saved.pages.map { $0.compactMap(TestAppCatalog.app) }
            return
        }
        let layout = SavedLayout(dock: TestAppCatalog.seedDock, pages: TestAppCatalog.seedPages)
        if let data = try? JSONEncoder().encode(layout) {
            defaults.set(data, forKey: Self.layoutKey)
        }
        defaults.set(true, forKey: Self.seededKey)
        dockApps = layout.dock.compactMap(TestAppCatalog.app)
        pageApps = layout.pages.map { $0.compactMap(TestAppCatalog.app) }
    }
}
