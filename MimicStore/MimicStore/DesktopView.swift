import SwiftUI

// 桌面骨架（0.3.11）：只保留壁纸、分页桌面、页点与悬浮 Dock。
// 布局参数沿用 0.3.8/0.3.9 的 ZC 实测表（HomePhoneLayout / HomeMetrics）。
// 设置图标、编辑模式、搜索胶囊、Home 键均已删除。

// MARK: - iPhone 主屏幕实测布局（与 ZC HomePhoneLayout 同表）

struct PhoneLayout {
    let iconSize: Double
    let sideInset: Double
    let firstRowTop: Double
    let rowPitch: Double
    let dockInset: Double
    let dockHeight: Double
    let dockPitch: Double
    let pillAboveDock: Double
    let dockCornerAdjustment: Double
    let displayCornerRadius: Double

    func columnPitch(screenWidth: Double) -> Double {
        (screenWidth - sideInset * 2 - iconSize) / 3
    }

    func dockCornerRadius(scale: Double) -> Double {
        guard dockInset > 0 else { return 0 }
        let aroundIcons = iconSize * 0.26 + sideInset - dockInset
        let aroundScreen = displayCornerRadius - dockInset
        let radius = max(aroundIcons, aroundScreen) + dockCornerAdjustment
        return scale > 0 ? (radius * scale).rounded() / scale : radius
    }

    static func portrait(_ size: CGSize) -> PhoneLayout {
        let width = Double(min(size.width, size.height))
        let height = Double(max(size.width, size.height))
        if let m = measured.first(where: { abs($0.width - width) < 0.5 && abs($0.height - height) < 0.5 }) {
            return m.layout
        }
        let nearest = measured.min { abs($0.width - width) < abs($1.width - width) }!
        let across = width / nearest.width
        let down = height / nearest.height
        let l = nearest.layout
        return PhoneLayout(
            iconSize: l.iconSize * min(across, down),
            sideInset: l.sideInset * across,
            firstRowTop: l.firstRowTop * down,
            rowPitch: l.rowPitch * down,
            dockInset: l.dockInset * across,
            dockHeight: l.dockHeight * min(across, down),
            dockPitch: l.dockPitch * across,
            pillAboveDock: l.pillAboveDock * down,
            dockCornerAdjustment: l.dockCornerAdjustment,
            displayCornerRadius: l.displayCornerRadius
        )
    }

    private static let measured: [(width: Double, height: Double, layout: PhoneLayout)] = [
        (375, 667, PhoneLayout(iconSize: 60, sideInset: 28, firstRowTop: 30, rowPitch: 86,
                               dockInset: 0, dockHeight: 92, dockPitch: 86, pillAboveDock: 14,
                               dockCornerAdjustment: 0, displayCornerRadius: 0)),
        (375, 812, PhoneLayout(iconSize: 64, sideInset: 24.67, firstRowTop: 67, rowPitch: 95,
                               dockInset: 10, dockHeight: 93.33, dockPitch: 87, pillAboveDock: 27.5,
                               dockCornerAdjustment: 0, displayCornerRadius: 39)),
        (390, 844, PhoneLayout(iconSize: 64, sideInset: 28, firstRowTop: 67, rowPitch: 98,
                               dockInset: 12, dockHeight: 96, dockPitch: 90, pillAboveDock: 32.83,
                               dockCornerAdjustment: 0, displayCornerRadius: 47.33)),
        (393, 852, PhoneLayout(iconSize: 64, sideInset: 28.17, firstRowTop: 80, rowPitch: 98.67,
                               dockInset: 12, dockHeight: 109.33, dockPitch: 86.33, pillAboveDock: 33,
                               dockCornerAdjustment: -2, displayCornerRadius: 55)),
        (402, 874, PhoneLayout(iconSize: 64, sideInset: 30.17, firstRowTop: 90, rowPitch: 100.33,
                               dockInset: 17, dockHeight: 103.33, dockPitch: 88, pillAboveDock: 35,
                               dockCornerAdjustment: -6, displayCornerRadius: 62)),
        (414, 896, PhoneLayout(iconSize: 64, sideInset: 33, firstRowTop: 70, rowPitch: 102.5,
                               dockInset: 12, dockHeight: 106, dockPitch: 94.5, pillAboveDock: 33.75,
                               dockCornerAdjustment: 0, displayCornerRadius: 41.5)),
        (420, 912, PhoneLayout(iconSize: 68, sideInset: 30.67, firstRowTop: 96, rowPitch: 104.67,
                               dockInset: 17, dockHeight: 108.67, dockPitch: 92.33, pillAboveDock: 35,
                               dockCornerAdjustment: -6, displayCornerRadius: 62)),
        (428, 926, PhoneLayout(iconSize: 68, sideInset: 32.17, firstRowTop: 72, rowPitch: 106.33,
                               dockInset: 14, dockHeight: 104.67, dockPitch: 98.33, pillAboveDock: 40.17,
                               dockCornerAdjustment: 0, displayCornerRadius: 53.33)),
        (430, 932, PhoneLayout(iconSize: 68, sideInset: 33, firstRowTop: 84, rowPitch: 106.67,
                               dockInset: 14, dockHeight: 106, dockPitch: 98.67, pillAboveDock: 40.17,
                               dockCornerAdjustment: 0, displayCornerRadius: 55)),
        (440, 956, PhoneLayout(iconSize: 68, sideInset: 35, firstRowTop: 94, rowPitch: 108.67,
                               dockInset: 17, dockHeight: 117.33, dockPitch: 96, pillAboveDock: 43,
                               dockCornerAdjustment: -6, displayCornerRadius: 62)),
    ]
}

// MARK: - 桌面度量（ZC HomeMetrics 的 iPhone 竖屏路径，精简版）

struct HomeLayout {
    let size: CGSize
    let iconSize: Double
    let pitch: CGSize
    let firstIconCenter: CGPoint
    let dockFrame: CGRect
    let dockPitch: Double
    let dockCornerRadius: Double
    let isDockFlush: Bool
    let pillCenter: CGPoint

    init(size: CGSize, safeArea: EdgeInsets) {
        self.size = size
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let portrait = size.height >= size.width
        isDockFlush = isPhone && portrait && safeArea.bottom == 0
        if isPhone && portrait {
            let layout = PhoneLayout.portrait(size)
            iconSize = layout.iconSize
            pitch = CGSize(width: layout.columnPitch(screenWidth: size.width), height: layout.rowPitch)
            firstIconCenter = CGPoint(x: layout.sideInset + iconSize / 2, y: layout.firstRowTop + iconSize / 2)
            // 与 ZC 一致：Dock 帧永远按实测 inset 悬浮（Home 键机型的实测
            // dockInset 本身为 0，自然贴底）；贴底时只把圆角归零。
            dockFrame = CGRect(
                x: layout.dockInset,
                y: size.height - layout.dockInset - layout.dockHeight,
                width: size.width - layout.dockInset * 2,
                height: layout.dockHeight
            )
            dockCornerRadius = isDockFlush ? 0 : layout.dockCornerRadius(scale: Double(UIScreen.main.scale))
            dockPitch = layout.dockPitch
            pillCenter = CGPoint(x: size.width / 2, y: dockFrame.minY - layout.pillAboveDock)
        } else {
            // iPad / 横屏：居中网格 + 底部悬浮 Dock（近似 iPadOS 比例）。
            let dockHeight = 107.0
            let dockBottom = 8.0
            dockFrame = CGRect(x: 8, y: size.height - dockBottom - dockHeight, width: size.width - 16, height: dockHeight)
            dockCornerRadius = 32
            dockPitch = 98.67
            pillCenter = CGPoint(x: size.width / 2, y: dockFrame.minY - 30)
            let top = max(safeArea.top, 20) + 24.8
            let bottom = pillCenter.y - 15 - 4
            let left = max(safeArea.leading, 24)
            let right = size.width - max(safeArea.trailing, 24)
            let pitchW = (right - left) / Double(DesktopMetrics.columns)
            let pitchH = (bottom - top) / Double(DesktopMetrics.rows)
            pitch = CGSize(width: pitchW, height: pitchH)
            iconSize = max(min(68, pitchH - 19.3 - 12, pitchW - 16), 20)
            firstIconCenter = CGPoint(x: left + pitchW / 2, y: top + (pitchH - iconSize - 19.3) / 2 + iconSize / 2)
        }
    }
}

// MARK: - 桌面

struct DesktopView: View {
    @StateObject private var store = DesktopStore()
    @State private var currentPage: Int? = 0
    @State private var openedApp: TestApp?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // 与 ZC 一致：外层 reader 留在安全区内，内层铺满屏幕，insets 由
        // 两者的帧差算出。直接在 ignoresSafeArea 的 reader 里读
        // safeAreaInsets 会全为 0（Dock 被误判贴底）。
        GeometryReader { safeArea in
            GeometryReader { screen in
                let layout = HomeLayout(
                    size: screen.size,
                    safeArea: Self.insets(of: safeArea.size, within: screen.frame(in: .named(Self.safeAreaSpace)))
                )
                ZStack {
                    wallpaper
                    pages(layout)
                    dock(layout)
                    pageDots(layout)
                    if let app = openedApp {
                        TestAppWindow(app: app) { openedApp = nil }
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                            .zIndex(10)
                    }
                }
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: openedApp)
            }
            .ignoresSafeArea()
        }
        .coordinateSpace(.named(Self.safeAreaSpace))
        .modifier(StatusBarSchemeModifier(dark: openedApp == nil || colorScheme == .dark))
    }

    private static let safeAreaSpace = "DesktopSafeArea"

    private static func insets(of safeArea: CGSize, within screen: CGRect) -> EdgeInsets {
        EdgeInsets(
            top: max(-screen.minY, 0),
            leading: max(-screen.minX, 0),
            bottom: max(screen.maxY - safeArea.height, 0),
            trailing: max(screen.maxX - safeArea.width, 0)
        )
    }

    // MARK: 壁纸

    private var wallpaper: some View {
        Group {
            if let image = store.wallpaperImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                DefaultWallpaperView()
            }
        }
        .overlay {
            if colorScheme == .dark {
                Color.black.opacity(0.22)
            }
        }
        .ignoresSafeArea()
    }

    // MARK: 分页（测试应用图标网格）

    private func pages(_ layout: HomeLayout) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(0..<store.pageCount, id: \.self) { page in
                    pageContent(page, layout)
                        .frame(width: layout.size.width, height: layout.size.height)
                        .id(page)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentPage)
    }

    private func pageContent(_ page: Int, _ layout: HomeLayout) -> some View {
        let apps = page < store.pageApps.count ? store.pageApps[page] : []
        return ZStack {
            Color.clear
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                let column = index % DesktopMetrics.columns
                let row = index / DesktopMetrics.columns
                let center = CGPoint(
                    x: layout.firstIconCenter.x + Double(column) * layout.pitch.width,
                    y: layout.firstIconCenter.y + Double(row) * layout.pitch.height
                )
                VStack(spacing: 5) {
                    TestAppIcon(app: app, size: layout.iconSize)
                    Text(app.name)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .lineLimit(1)
                }
                .frame(width: layout.pitch.width)
                .contentShape(Rectangle())
                .onTapGesture { openedApp = app }
                .contextMenu {
                    Button { openedApp = app } label: {
                        Label("打开", systemImage: "arrow.up.forward.app")
                    }
                }
                .position(x: center.x, y: center.y + 9)
            }
        }
    }

    // MARK: Dock（悬浮玻璃 + 测试应用）

    private func dock(_ layout: HomeLayout) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: layout.dockCornerRadius, style: .continuous)
                .fill(.clear)
                .frame(width: layout.dockFrame.width, height: layout.dockFrame.height)
                .modifier(DockGlass(cornerRadius: layout.dockCornerRadius))
                .position(x: layout.dockFrame.midX, y: layout.dockFrame.midY)
            ForEach(Array(store.dockApps.enumerated()), id: \.element.id) { index, app in
                let offset = (Double(index) - Double(store.dockApps.count - 1) / 2) * layout.dockPitch
                TestAppIcon(app: app, size: layout.iconSize)
                    .contentShape(Rectangle())
                    .onTapGesture { openedApp = app }
                    .contextMenu {
                        Button { openedApp = app } label: {
                            Label("打开", systemImage: "arrow.up.forward.app")
                        }
                    }
                    .position(x: layout.dockFrame.midX + offset, y: layout.dockFrame.midY)
            }
        }
    }

    // MARK: 页点（Dock 上方玻璃胶囊）

    private func pageDots(_ layout: HomeLayout) -> some View {
        HStack(spacing: 7.67) {
            ForEach(0..<store.pageCount, id: \.self) { page in
                Circle()
                    .fill(page == (currentPage ?? 0) ? Color.white : Color.white.opacity(0.45))
                    .frame(width: 6.33, height: 6.33)
            }
        }
        .frame(height: 30)
        .padding(.horizontal, 21)
        .modifier(DockGlass(cornerRadius: 15, capsule: true))
        .animation(.easeInOut(duration: 0.25), value: currentPage)
        .position(layout.pillCenter)
    }
}

// MARK: - 状态栏样式（桌面上浅色文字；.statusBar placement 仅 iOS 27+）

struct StatusBarSchemeModifier: ViewModifier {
    let dark: Bool
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.toolbarColorScheme(dark ? .dark : nil, for: .statusBar)
        } else {
            content
        }
    }
}

// MARK: - Dock 玻璃（ZC HomeGlass 的 dock 样式）

struct DockGlass: ViewModifier {
    let cornerRadius: Double
    var capsule = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if capsule {
                content.glassEffect(colorScheme == .dark ? .clear : .clear.tint(Color.white.opacity(0.12)), in: .capsule)
            } else {
                content.glassEffect(colorScheme == .dark ? .clear : .clear.tint(Color.white.opacity(0.12)), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content.background {
                Group {
                    if capsule {
                        Capsule().fill(Color(white: 0.067))
                            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.12), Color(white: 0.24)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    } else {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color(white: 0.067))
                            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.12), Color(white: 0.24)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    }
                }
            }
        }
    }
}

// MARK: - 默认壁纸（Jonny 的山湖图，与 ZC 默认壁纸同一张）

struct DefaultWallpaperView: View {
    var body: some View {
        // 优先读包内散装 jpg（本地构建不依赖 Assets.car 解码），没有再走资产目录。
        if let path = Bundle.main.path(forResource: "DefaultWallpaper", ofType: "jpg"),
           let image = UIImage(contentsOfFile: path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Image("DefaultWallpaper")
                .resizable()
                .scaledToFill()
        }
    }
}

// MARK: - 测试应用图标（通用字形 + 品牌感渐变底，非苹果原图）

struct TestAppIcon: View {
    let app: TestApp
    let size: Double

    var body: some View {
        let radius = size * 0.2237
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(hex: app.topHex), Color(hex: app.bottomHex)],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                }
            glyph
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
    }

    @ViewBuilder
    private var glyph: some View {
        let image = Image(systemName: app.symbol)
            .font(.system(size: size * 0.52, weight: .medium))
        if app.multicolor {
            image.symbolRenderingMode(.multicolor)
        } else {
            image.foregroundStyle(Color(hex: app.glyphHex))
        }
    }
}

// MARK: - 测试应用占位窗口（浅色白底 / 深色黑底，居中应用名）

struct TestAppWindow: View {
    let app: TestApp
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            (dark ? Color.black : Color.white)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                TestAppIcon(app: app, size: 88)
                Text(app.name)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(dark ? Color.white : Color.black)
                Text("测试应用 · \(dark ? "深色" : "浅色")占位窗口")
                    .font(.system(size: 14))
                    .foregroundStyle(dark ? Color.white.opacity(0.55) : Color.black.opacity(0.5))
            }
            VStack {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(dark ? Color.white.opacity(0.75) : Color.black.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Capsule()
                    .fill(dark ? Color.white.opacity(0.6) : Color.black.opacity(0.35))
                    .frame(width: 134, height: 5)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, 54)
        }
        .offset(y: dragOffset)
        .gesture(
            DragGesture()
                .onChanged { value in
                    // 上滑关闭（Home 手势等价）；下拉也允许跟手，松手回弹。
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    if value.translation.height < -70 || value.predictedEndTranslation.height < -140 {
                        onClose()
                    }
                    dragOffset = 0
                }
        )
    }
}
