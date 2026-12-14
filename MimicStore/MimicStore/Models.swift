import Foundation
import SwiftUI

// MimicStore 0.3.11 精简骨架：只保留桌面、Dock 与壁纸（新图标：M 方块与手提袋 S）。
// 设置/配置、编辑模式、图标与 LiveProcess 扩展均已删除（见 2026-12-14 决定）。

enum DesktopMetrics {
    static let columns = 4
    static let rows = 6
}

// MARK: - 存储（仅壁纸）

final class DesktopStore: ObservableObject {
    @Published private(set) var wallpaperImage: UIImage?

    /// 空桌面保留两页，分页与页点照常工作。
    let pageCount = 2

    private var wallpaperURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wallpaper.jpg")
    }

    init() {
        // 沿用旧版存下的自定义壁纸（若有）；没有则用内置默认壁纸。
        if let data = try? Data(contentsOf: wallpaperURL) {
            wallpaperImage = UIImage(data: data)
        }
    }
}
