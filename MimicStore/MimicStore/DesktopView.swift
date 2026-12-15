import SwiftUI
import PhotosUI

// 桌面（0.3.16）：壁纸、分页桌面、页点/搜索胶囊、悬浮 Dock、
// iOS 式应用打开/关闭缩放动画（圆角随缩放插值到屏幕圆角）。
// 0.3.16：缩放目标帧锚定物理屏幕 UIScreen.main.bounds（全局坐标），
// 落定后窗口四边与屏幕严丝合缝；打开时把目标帧与屏幕尺寸记入日志。
// 重置布局改为系统应用在前、其余按名称排序并逐页填满；减号徽章
// 改为 iOS 系统同款（近白色圆压图标左上角、深色减号、柔和阴影）。
// 桌面操作遵循 iOS、实现参照 ZC：长按图标出菜单（编辑屏幕进编辑模式）、
// 长按空白进编辑模式；编辑模式内按住图标拾起拖拽，图标实时让位（reflow），
// 边缘停留翻页，减号徽章移除，顶栏双胶囊 + 状态栏隐藏。
// 文件夹功能已移除（Jonny 2026-12-15：bug 太多）；拖过其他图标只做让位。
// 布局参数沿用 ZC 实测表（HomePhoneLayout / HomeMetrics）。

// MARK: - iOS 式应用打开/关闭缩放动画参数

enum AppZoomAnimation {
    static let openSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let closeSpring = Animation.spring(response: 0.40, dampingFraction: 0.88)
    static let settleDelay: TimeInterval = 0.46
    static let desktopScale: CGFloat = 0.95
    static let desktopDim: Double = 0.28
    static let windowIconSize: CGFloat = 88
    static let iconCenterYOffset: CGFloat = -45
    static let contentFadeStart: CGFloat = 0.45
    static let contentFadeEnd: CGFloat = 0.85
    static let dragCloseDistance: CGFloat = 320
    /// 图标圆角比例（与图标渲染一致：0.2237 × 边长，连续曲率）。
    static let iconCornerRatio: CGFloat = 0.2237
    /// 帧进度曲线指数：帧插值领先弹簧进度，边缘提前到位。
    /// 弹簧 ease-out 尾段很长，若帧与进度线性绑定，卡片边缘会爬行
    /// 最后一段，左侧留一条桌面图标条迟迟不消（0.3.14 实测）。
    static let frameProgressExponent: CGFloat = 2.2

    /// 帧进度：由弹簧进度 p 映射，q(0)=0、q(1)=1 且全程领先 p；
    /// p 接近 1 时直接吸附到 1，保证落定后窗口严丝合缝全屏。
    static func frameProgress(_ p: CGFloat) -> CGFloat {
        let clamped = min(max(p, 0), 1)
        if clamped >= 0.999 { return 1 }
        return 1 - pow(1 - clamped, frameProgressExponent)
    }

    /// 缩放动画的目标帧：物理屏幕 bounds（忽略安全区），落定后
    /// 窗口四边与屏幕边缘严丝合缝、圆角与物理屏幕圆角重合（iOS 同款）。
    /// 不得用布局/安全区尺寸代替——0.3.15 实测落定帧四边内缩。
    static var fullScreenFrame: CGRect { UIScreen.main.bounds }

    /// 设备屏幕圆角半径（全屏窗口的落点圆角，iOS 同款）。
    /// 读 UIScreen 的实际值，读不到时回退到刘海/灵动岛机型常见值。
    static let screenCornerRadius: CGFloat = {
        let screen = UIScreen.main
        let key = "_displayCornerRadius"
        if screen.responds(to: NSSelectorFromString(key)),
           let value = screen.value(forKey: key) as? CGFloat, value > 0 {
            return value
        }
        return 55
    }()
}

// MARK: - 编辑/拖拽参数（ZC HomeDesign 同款数值）

enum EditDesign {
    /// 编辑模式内按住多久拾起图标。
    static let pickUpDelay = 0.15
    /// 拾起后手指移动超过此距离算拖动。
    static let tapSlop = 10.0
    /// 拾起图标的放大倍数。
    static let liftedScale = 1.12
    /// 图标让位动画与延迟。
    static let reflow = Animation.spring(duration: 0.35, bounce: 0.12)
    static let reflowDelay: TimeInterval = 0.11
    /// 落点飞行动画。
    static let drop = Animation.spring(duration: 0.4, bounce: 0.12)
    /// 边缘翻页：距边距离与停留时长（持续停留则连续翻页）。
    static let pageTurnEdge = 28.0
    static let pageTurnDelay: TimeInterval = 0.55
    /// 编辑模式进出动画。
    static let modeChange = Animation.spring(duration: 0.3)
    /// 长按菜单关闭后进编辑模式的等待（避免菜单预览下图标先抖起来）。
    static let menuCloseDelay: TimeInterval = 0.4
    /// 减号徽章（iOS 系统同款，Jonny 真机参考图实测：68pt 图标上
    /// 直径约 27pt、圆心正压图标左上角点、近白色圆 + 深色减号 +
    /// 柔和阴影）。直径按图标边长比例缩放。
    static let minusBadgeDiameterRatio = 0.41
    static let minimumTouchSize = 44.0
    // 抖动（SpringBoard 参数）
    static let jiggleTilt = 0.03
    static let jiggleShift = 0.4
    static let jiggleTiltDuration = 0.128
    static let jiggleShiftXDuration = 0.134
    static let jiggleShiftYDuration = 0.142
    static let jiggleSettle = Animation.easeOut(duration: 0.3)
}

// MARK: - 拖拽面包屑日志（Documents/MimicDrag.log，真机异常时可定位）

enum MimicDragLog {
    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MimicDrag.log"),
              let data = line.data(using: .utf8) else { return }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.intValue, size > 256_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - 帧上报（缩放动画起终点）

struct IconFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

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
    /// 编辑模式顶栏（ZC HomeMetrics 同款）：胶囊中心纵坐标、左右边距、胶囊尺寸。
    let editControlsCenterY: Double
    let editControlsInset: Double
    let editCapsuleSize: CGSize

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
            dockFrame = CGRect(
                x: layout.dockInset,
                y: size.height - layout.dockInset - layout.dockHeight,
                width: size.width - layout.dockInset * 2,
                height: layout.dockHeight
            )
            dockCornerRadius = isDockFlush ? 0 : layout.dockCornerRadius(scale: Double(UIScreen.main.scale))
            dockPitch = layout.dockPitch
            pillCenter = CGPoint(x: size.width / 2, y: dockFrame.minY - layout.pillAboveDock)
            editCapsuleSize = CGSize(width: 66, height: 28)
            editControlsCenterY = max(safeArea.top * 0.53, editCapsuleSize.height / 2 + 4)
            editControlsInset = max(size.width * (39.0 / 402.0), 16)
        } else {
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
            editCapsuleSize = CGSize(width: 59.5, height: 25.5)
            editControlsCenterY = 16 + editCapsuleSize.height / 2
            editControlsInset = max(safeArea.leading, safeArea.trailing) + 16
        }
    }

    func slotCenter(page: Int, slot: Int) -> CGPoint {
        let column = slot % DesktopMetrics.columns
        let row = slot / DesktopMetrics.columns
        return CGPoint(
            x: firstIconCenter.x + Double(column) * pitch.width,
            y: firstIconCenter.y + Double(row) * pitch.height
        )
    }

    /// 某格图标的帧（图标本体，不含下方名称）。
    func iconFrame(slot: Int) -> CGRect {
        let center = slotCenter(page: 0, slot: slot)
        return CGRect(
            x: center.x - iconSize / 2,
            y: center.y - iconSize / 2,
            width: iconSize, height: iconSize
        )
    }

    /// Dock 图标中心：按实际个数居中排布（iOS Dock 无空隙）。
    func dockIconCenter(index: Int, count: Int) -> CGPoint {
        CGPoint(
            x: dockFrame.midX + (Double(index) - Double(max(count, 1) - 1) / 2) * dockPitch,
            y: dockFrame.midY
        )
    }

    func center(of target: DropTarget, dockCount: Int) -> CGPoint {
        switch target {
        case .dock(let i): return dockIconCenter(index: i, count: dockCount)
        case .page(let p, let s): return slotCenter(page: p, slot: s)
        }
    }
}

// MARK: - 拖拽状态（ZC HomeDrag 同构）

struct DragState {
    var item: DesktopItem
    var source: DragSource
    /// 手指到图标中心的偏移，拾起时图标不跳到指尖下。
    var grabOffset: CGSize
    /// 拾起图标当前中心（跟随手指）。
    var center: CGPoint
    /// 当前落点（预览已让位到此）。
    var target: DropTarget?
    /// 当前预览布局。
    var preview: DesktopStore.LayoutPreview
    /// 手指是否移动超过点按容差。
    var hasMoved = false
    /// 第二根手指点按加入的图标（iOS 多选拖拽）。
    var extras: [DesktopItem] = []
    /// 落点飞行中。
    var isDropping = false

    var items: [DesktopItem] { [item] + extras }
}

// MARK: - 桌面

struct DesktopView: View {
    @StateObject private var store = DesktopStore()
    @State private var currentPage: Int? = 0
    @State private var openedApp: TestApp?
    @State private var iconFrames: [String: CGRect] = [:]
    @State private var sourceFrame: CGRect?
    @State private var zoomProgress: CGFloat = 0
    @State private var editing = false
    @State private var drag: DragState?
    @State private var pendingTarget: DropTarget?
    @State private var pendingRemoval: DesktopItem?
    @State private var closeWork: DispatchWorkItem?
    @State private var zoomSettleLogWork: DispatchWorkItem?
    @State private var reflowWork: DispatchWorkItem?
    @State private var pageTurnWork: DispatchWorkItem?
    @State private var pageTurnDirection = 0
    @State private var dropWatchdog: DispatchWorkItem?
    @State private var dragEndedAt = Date.distantPast
    @State private var wallpaperPickerItem: PhotosPickerItem?
    @State private var showWallpaperPicker = false
    @State private var showResetLayoutConfirm = false
    @Environment(\.colorScheme) private var colorScheme

    static let rootSpace = "DesktopRoot"
    private static let safeAreaSpace = "DesktopSafeArea"

    /// 正在显示的布局：拖动中为预览（图标已让位），否则为已提交布局。
    private var shown: DesktopStore.LayoutPreview {
        drag?.preview ?? store.currentPreview
    }

    private var shownPageCount: Int { max(shown.pages.count, 1) }

    var body: some View {
        GeometryReader { safeArea in
            GeometryReader { screen in
                let insets = Self.insets(of: safeArea.size, within: screen.frame(in: .named(Self.safeAreaSpace)))
                let layout = HomeLayout(size: screen.size, safeArea: insets)
                // 布局坐标系在全局（物理屏幕）坐标中的原点：缩放动画的
                // 起终帧统一换算到全局坐标，不依赖布局尺寸是否等于屏幕。
                let layoutOrigin = screen.frame(in: .global).origin
                ZStack {
                    Color.clear
                        .ignoresSafeArea()
                    desktopGroup(layout, layoutOrigin: layoutOrigin)
                    Color.black.opacity(desktopDimOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                    if let app = openedApp {
                        appZoomOverlay(app, layout, layoutOrigin: layoutOrigin)
                            .zIndex(10)
                    }
                    if editing {
                        editControls(layout)
                            .zIndex(28)
                            .transition(.opacity)
                    }
                    if let drag {
                        liftedIcon(drag, layout)
                            .zIndex(30)
                    }
                }
                .coordinateSpace(.named(Self.rootSpace))
                .onPreferenceChange(IconFramePreferenceKey.self) { iconFrames = $0 }
                .onChange(of: shownPageCount) { _, count in
                    if let page = currentPage, page >= count { currentPage = count - 1 }
                }
            }
            .ignoresSafeArea()
        }
        .coordinateSpace(.named(Self.safeAreaSpace))
        .preferredColorScheme(store.appearanceMode.colorScheme)
        .modifier(StatusBarSchemeModifier(dark: openedApp == nil || colorScheme == .dark))
        // 与 ZC 一致：编辑模式的胶囊占状态栏的位置，状态栏隐藏。
        // statusBarHidden 全版本有效（ZC 实测 iOS 27 的 toolbarVisibility
        // 在无工具栏层级里不生效）。
        .statusBarHidden(editing)
        .onChange(of: wallpaperPickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run { store.setWallpaper(image) }
                }
            }
        }
        .confirmationDialog(
            pendingRemoval.map { "移除“\($0.displayName)”？" } ?? "",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("从主屏幕移除", role: .destructive) {
                if let item = pendingRemoval {
                    MimicDragLog.write("remove item=\(item.id)")
                    store.removeFromDesktop(item)
                }
                pendingRemoval = nil
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        }
        .confirmationDialog("重置主屏幕布局？", isPresented: $showResetLayoutConfirm, titleVisibility: .visible) {
            Button("重置布局", role: .destructive) {
                store.resetLayout()
                exitEditMode()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("图标将恢复为初始排列。")
        }
    }

    private static func insets(of safeArea: CGSize, within screen: CGRect) -> EdgeInsets {
        EdgeInsets(
            top: max(-screen.minY, 0),
            leading: max(-screen.minX, 0),
            bottom: max(screen.maxY - safeArea.height, 0),
            trailing: max(screen.maxX - safeArea.width, 0)
        )
    }

    private var desktopDimOpacity: Double {
        store.zoomAnimationEnabled ? AppZoomAnimation.desktopDim * Double(zoomProgress) : 0
    }

    private var desktopScaleFactor: CGFloat {
        store.zoomAnimationEnabled ? 1 - (1 - AppZoomAnimation.desktopScale) * zoomProgress : 1
    }

    // MARK: 桌面组（壁纸 + 分页 + Dock + 胶囊）

    private func desktopGroup(_ layout: HomeLayout, layoutOrigin: CGPoint) -> some View {
        Group {
            wallpaper
            pages(layout)
            dock(layout)
            pill(layout, layoutOrigin: layoutOrigin)
        }
        .scaleEffect(desktopScaleFactor)
        .allowsHitTesting(openedApp == nil)
    }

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
        .onTapGesture { if editing { exitEditMode() } }
        .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
    }

    // MARK: 分页（按预览布局渲染，图标让位带 reflow 动画）

    private func pages(_ layout: HomeLayout) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(0..<shownPageCount, id: \.self) { page in
                    pageContent(page, layout)
                        .frame(width: layout.size.width, height: layout.size.height)
                        .id(page)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentPage)
        .scrollDisabled(editing || openedApp != nil)
    }

    private func pageContent(_ page: Int, _ layout: HomeLayout) -> some View {
        let slots = page < shown.pages.count ? shown.pages[page] : []
        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { if editing { exitEditMode() } }
                .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
            ForEach(anchorItems(slots), id: \.item.id) { entry in
                itemCell(entry.item, source: .page(page, entry.slot), layout: layout)
                    .position(cellPosition(page: page, slot: entry.slot, item: entry.item, layout: layout))
            }
        }
    }

    /// 页面上所有条目（空格跳过）。
    private func anchorItems(_ slots: [DesktopItem?]) -> [(slot: Int, item: DesktopItem)] {
        slots.enumerated().compactMap { index, item in
            item.map { (slot: index, item: $0) }
        }
    }

    private func cellPosition(page: Int, slot: Int, item: DesktopItem, layout: HomeLayout) -> CGPoint {
        let frame = layout.iconFrame(slot: slot)
        // 格子 = 图标 + 下方名称；定位点取图标中心下方半个名称高。
        return CGPoint(x: frame.midX, y: frame.midY + 9)
    }

    // MARK: Dock（图标居中排布，无空隙）

    private func dock(_ layout: HomeLayout) -> some View {
        let items = shown.dock.compactMap { $0 }
        return ZStack {
            RoundedRectangle(cornerRadius: layout.dockCornerRadius, style: .continuous)
                .fill(.clear)
                .frame(width: layout.dockFrame.width, height: layout.dockFrame.height)
                .modifier(DockGlass(cornerRadius: layout.dockCornerRadius))
                .position(x: layout.dockFrame.midX, y: layout.dockFrame.midY)
                .onTapGesture { if editing { exitEditMode() } }
                .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                dockCell(item, layout: layout)
                    .position(layout.dockIconCenter(index: index, count: items.count))
            }
        }
    }

    // MARK: 胶囊（第一页「搜索」，其余页页点，与 iOS 26 一致）

    private func pill(_ layout: HomeLayout, layoutOrigin: CGPoint) -> some View {
        let showSearch = (currentPage ?? 0) == 0 && !editing && openedApp == nil
        return Group {
            if showSearch {
                Button {
                    if let settings = TestAppCatalog.app("settings") {
                        openApp(settings, frame: pillFrame(layout, layoutOrigin: layoutOrigin))
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                        Text("搜索")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white)
                    .frame(height: 30)
                    .padding(.horizontal, 14)
                    .modifier(DockGlass(cornerRadius: 15, capsule: true))
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 7.67) {
                    ForEach(0..<shownPageCount, id: \.self) { page in
                        Circle()
                            .fill(page == (currentPage ?? 0) ? Color.white : Color.white.opacity(0.45))
                            .frame(width: 6.33, height: 6.33)
                    }
                }
                .frame(height: 30)
                .padding(.horizontal, 21)
                .modifier(DockGlass(cornerRadius: 15, capsule: true))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: currentPage)
        .animation(.easeInOut(duration: 0.25), value: showSearch)
        .position(layout.pillCenter)
    }

    /// 搜索胶囊的全局帧（缩放动画起点，须与图标帧同为全局坐标）。
    private func pillFrame(_ layout: HomeLayout, layoutOrigin: CGPoint) -> CGRect {
        CGRect(
            x: layoutOrigin.x + layout.pillCenter.x - 40,
            y: layoutOrigin.y + layout.pillCenter.y - 15,
            width: 80, height: 30
        )
    }

    // MARK: 条目格（网格 / Dock）

    private func itemCell(_ item: DesktopItem, source: DragSource, layout: HomeLayout) -> some View {
        let isDragged = drag?.items.contains(where: { $0.id == item.id }) == true
        return VStack(spacing: 5) {
            itemIcon(item, layout: layout)
                .background(frameReporter(item.id))
                .overlay(alignment: .topLeading) {
                    if editing, isRemovable(item) {
                        MinusBadge(title: item.displayName, diameter: layout.iconSize * EditDesign.minusBadgeDiameterRatio) { pendingRemoval = item }
                            // 圆心正压图标左上角点（iOS 同款，纵向实测低约 2pt）。
                            .offset(x: -EditDesign.minimumTouchSize / 2,
                                    y: -EditDesign.minimumTouchSize / 2 + 2)
                    }
                }
            Text(item.displayName)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .lineLimit(1)
                .frame(width: layout.pitch.width)
        }
        .opacity(isDragged ? 0 : cellOpacity(item))
        .modifier(JiggleModifier(isActive: editing && !isDragged, seed: Self.seed(item.id)))
        .contentShape(Rectangle())
        .onTapGesture { tapItem(item) }
        .gesture(editing ? editDragGesture(itemID: item.id, layout: layout) : nil)
        .contextMenu { if !editing { iconMenu(item) } }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: layout.iconSize * 0.2237, style: .continuous))
        .animation(EditDesign.reflow, value: shown)
    }

    private func dockCell(_ item: DesktopItem, layout: HomeLayout) -> some View {
        let isDragged = drag?.items.contains(where: { $0.id == item.id }) == true
        return itemIcon(item, layout: layout)
            .background(frameReporter(item.id))
            .overlay(alignment: .topLeading) {
                if editing, isRemovable(item) {
                    MinusBadge(title: item.displayName, diameter: layout.iconSize * EditDesign.minusBadgeDiameterRatio) { pendingRemoval = item }
                        .offset(x: -EditDesign.minimumTouchSize / 2,
                                y: -EditDesign.minimumTouchSize / 2 + 2)
                }
            }
            .opacity(isDragged ? 0 : cellOpacity(item))
            .modifier(JiggleModifier(isActive: editing && !isDragged, seed: Self.seed(item.id)))
            .contentShape(Rectangle())
            .onTapGesture { tapItem(item) }
            .gesture(editing ? editDragGesture(itemID: item.id, layout: layout) : nil)
            .contextMenu { if !editing { iconMenu(item) } }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: layout.iconSize * 0.2237, style: .continuous))
            .animation(EditDesign.reflow, value: shown)
    }

    /// 减号徽章只给普通应用（设置不可移除，与 ZC 一致）。
    private func isRemovable(_ item: DesktopItem) -> Bool {
        item.appID != "settings"
    }

    private func cellOpacity(_ item: DesktopItem) -> Double {
        if let openedApp, item.appID == openedApp.id {
            return max(0, 1 - Double(zoomProgress) * 3)
        }
        return 1
    }

    @ViewBuilder
    private func itemIcon(_ item: DesktopItem, layout: HomeLayout) -> some View {
        if let app = item.app {
            TestAppIcon(app: app, size: layout.iconSize)
        }
    }

    private func frameReporter(_ itemID: String) -> some View {
        GeometryReader { geo in
            // 全局坐标：缩放动画的起点帧直接与物理屏幕目标帧同系插值，
            // 不受布局坐标系原点/尺寸影响。
            Color.clear.preference(key: IconFramePreferenceKey.self, value: [itemID: geo.frame(in: .global)])
        }
    }

    // MARK: 拾起的图标（跟随手指，含多选堆叠计数）

    private func liftedIcon(_ drag: DragState, _ layout: HomeLayout) -> some View {
        return ZStack {
            if drag.extras.count >= 2 {
                liftedTile(drag.extras[1], layout: layout)
                    .scaleEffect(EditDesign.liftedScale)
                    .offset(x: 7, y: -7)
                    .opacity(0.7)
            }
            if let extra = drag.extras.first {
                liftedTile(extra, layout: layout)
                    .scaleEffect(EditDesign.liftedScale)
                    .offset(x: 4, y: -4)
                    .opacity(0.85)
            }
            liftedTile(drag.item, layout: layout)
                .scaleEffect(EditDesign.liftedScale)
            if !drag.extras.isEmpty {
                Text("\(drag.items.count)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Color(hex: 0xFF3B30), in: .circle)
                    .offset(x: layout.iconSize / 2 * EditDesign.liftedScale - 4,
                            y: -layout.iconSize / 2 * EditDesign.liftedScale + 4)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .position(drag.center)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func liftedTile(_ item: DesktopItem, layout: HomeLayout) -> some View {
        if let app = item.app {
            TestAppIcon(app: app, size: layout.iconSize)
        }
    }

    // MARK: 编辑模式顶栏（参考 ZC HomeEditControls：左「编辑」菜单、右「完成」）

    private func editControls(_ layout: HomeLayout) -> some View {
        HStack {
            Menu {
                Section {
                    Menu {
                        if store.removedApps.isEmpty {
                            Text("无可添加的应用")
                        } else {
                            ForEach(store.removedApps) { app in
                                Button(app.name) {
                                    store.addToDesktop(appID: app.id, preferredPage: currentPage ?? 0)
                                }
                            }
                        }
                    } label: {
                        Label("添加应用", systemImage: "plus")
                    }
                    Button("编辑壁纸", systemImage: "camera.macro") {
                        wallpaperPickerItem = nil
                        showWallpaperPicker = true
                    }
                    Button("恢复默认壁纸", systemImage: "photo") {
                        store.restoreDefaultWallpaper()
                    }
                    .disabled(store.wallpaperImage == nil)
                }
                Section {
                    Menu {
                        Picker("外观", selection: $store.appearanceMode) {
                            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("外观", systemImage: "paintbrush")
                    }
                }
                Section {
                    Button("重置主屏幕布局", systemImage: "arrow.counterclockwise", role: .destructive) {
                        showResetLayoutConfirm = true
                    }
                }
            } label: {
                EditCapsule(title: "编辑", size: layout.editCapsuleSize)
            }
            .tint(.primary)
            Spacer()
            Button {
                exitEditMode()
            } label: {
                EditCapsule(title: "完成", size: layout.editCapsuleSize)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, layout.editControlsInset)
        .frame(width: layout.size.width)
        .position(x: layout.size.width / 2, y: layout.editControlsCenterY)
        .photosPicker(isPresented: $showWallpaperPicker, selection: $wallpaperPickerItem, matching: .images)
    }

    // MARK: 长按菜单（iOS 式，单色符号；编辑模式下为空，改为拾起拖拽）

    @ViewBuilder
    private func iconMenu(_ item: DesktopItem) -> some View {
        Group {
            if item.appID == "settings" {
                Button("编辑屏幕", systemImage: "apps.iphone") { enterEditModeAfterMenu() }
                Button("编辑壁纸", systemImage: "camera.macro") {
                    wallpaperPickerItem = nil
                    showWallpaperPicker = true
                }
                Menu {
                    Picker("外观", selection: $store.appearanceMode) {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("外观", systemImage: "paintbrush")
                }
            } else {
                Button("编辑屏幕", systemImage: "apps.iphone") { enterEditModeAfterMenu() }
                Button("从主屏幕移除", systemImage: "minus.circle", role: .destructive) {
                    pendingRemoval = item
                }
            }
        }
        .tint(.primary)
    }

    // MARK: 编辑模式进出

    private func enterEditMode() {
        guard !editing else { return }
        MimicDragLog.write("enter edit mode")
        withAnimation(EditDesign.modeChange) { editing = true }
    }

    /// 从长按菜单进编辑模式：等菜单收起后再抖，避免菜单预览落在已倾斜的图标上。
    private func enterEditModeAfterMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + EditDesign.menuCloseDelay) { enterEditMode() }
    }

    private func exitEditMode() {
        guard editing else { return }
        if drag != nil { commitDrop() }
        MimicDragLog.write("exit edit mode")
        withAnimation(EditDesign.modeChange) { editing = false }
    }

    private func tapItem(_ item: DesktopItem) {
        guard Date().timeIntervalSince(dragEndedAt) > 0.3 else { return }
        if editing {
            // 拖拽中点按另一图标：加入堆叠一起移动（iOS 多选拖拽）。
            if let current = drag, current.item.id != item.id, !current.isDropping {
                joinDrag(item)
            }
            return
        }
        if let app = item.app {
            openApp(app, frame: iconFrames[item.id])
        }
    }

    // MARK: 编辑模式拖拽（按住拾起 → 跟随 → 让位/合成/翻页 → 落点飞行）

    /// 手势只捕获 itemID：预览变化时手势值不变，拖动不会被取消；来源在拾起时按当前布局解析。
    private func editDragGesture(itemID: String, layout: HomeLayout) -> some Gesture {
        LongPressGesture(minimumDuration: EditDesign.pickUpDelay, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.rootSpace)))
            .onChanged { value in
                guard case .second(true, let dragValue?) = value else { return }
                dragChanged(itemID: itemID, finger: dragValue.location, start: dragValue.startLocation, layout: layout)
            }
            .onEnded { value in
                guard case .second(_, _) = value else { return }
                iconReleased(itemID: itemID, layout: layout)
            }
    }

    private func resolveDragItem(_ itemID: String) -> (item: DesktopItem, source: DragSource)? {
        for (pageIndex, page) in shown.pages.enumerated() {
            if let slot = page.firstIndex(where: { $0?.id == itemID }), let item = page[slot] {
                return (item, .page(pageIndex, slot))
            }
        }
        if let slot = shown.dock.firstIndex(where: { $0?.id == itemID }), let item = shown.dock[slot] {
            return (item, .dock(slot))
        }
        return nil
    }

    private func dragChanged(itemID: String, finger: CGPoint, start: CGPoint, layout: HomeLayout) {
        guard editing, openedApp == nil else { return }
        if let current = drag, current.item.id != itemID {
            cancelDrag()
        }
        if drag == nil {
            guard let resolved = resolveDragItem(itemID) else { return }
            let item = resolved.item
            let source = resolved.source
            let origin = store.slot(of: item) ?? source.target
            let center = iconCenter(of: origin, item: item, layout: layout)
            let grabOffset = CGSize(width: center.x - start.x, height: center.y - start.y)
            drag = DragState(item: item, source: source, grabOffset: grabOffset, center: center,
                             target: origin, preview: store.currentPreview)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            MimicDragLog.write("pickup item=\(item.id) source=\(source) center=\(Self.pointText(center))")
        }
        guard var current = drag, current.item.id == itemID, !current.isDropping else { return }
        if !current.hasMoved, hypot(finger.x - start.x, finger.y - start.y) > EditDesign.tapSlop {
            current.hasMoved = true
        }
        current.center = CGPoint(x: finger.x + current.grabOffset.width, y: finger.y + current.grabOffset.height)
        drag = current
        followOnDesktop(finger: finger, layout: layout)
    }

    private func iconCenter(of target: DropTarget, item: DesktopItem, layout: HomeLayout) -> CGPoint {
        switch target {
        case .dock:
            let items = shown.dock.compactMap { $0 }
            let index = items.firstIndex(where: { $0.id == item.id }) ?? 0
            return layout.dockIconCenter(index: index, count: items.count)
        case .page(let page, let slot):
            return layout.slotCenter(page: page, slot: slot)
        }
    }

    private func followOnDesktop(finger: CGPoint, layout: HomeLayout) {
        guard let current = drag else { return }
        scheduleReflow(to: dropTarget(at: current.center, layout: layout), layout: layout)
        updatePageTurn(finger: finger, layout: layout)
    }

    // MARK: 落点判定

    /// 拖动图标当前中心对应的落点：Dock 内为 Dock 插入位，否则为最近格子。
    /// 拖过其他图标只触发让位（文件夹已移除，不再合成）。
    private func dropTarget(at center: CGPoint, layout: HomeLayout) -> DropTarget {
        guard let current = drag else { return .page(currentPage ?? 0, 0) }
        if layout.dockFrame.insetBy(dx: -6, dy: -16).contains(center) {
            let items = current.preview.dock.compactMap { $0 }
            var bestIndex = items.count
            var bestDistance = Double.greatestFiniteMagnitude
            for index in 0...items.count {
                let c = layout.dockIconCenter(index: index, count: max(items.count, 1))
                let d = abs(center.x - c.x)
                if d < bestDistance { bestDistance = d; bestIndex = index }
            }
            return .dock(min(bestIndex, DesktopMetrics.dockSlots - 1))
        }
        return dropTargetOnPage(currentPage ?? 0, center: center, layout: layout)
    }

    // MARK: 让位 / 翻页调度

    private func scheduleReflow(to target: DropTarget, layout: HomeLayout) {
        guard target != pendingTarget else { return }
        pendingTarget = target
        reflowWork?.cancel(); reflowWork = nil
        guard target != drag?.target else { return }
        let work = DispatchWorkItem { movePreview(to: target, layout: layout) }
        reflowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + EditDesign.reflowDelay, execute: work)
    }

    private func movePreview(to target: DropTarget, layout: HomeLayout) {
        guard var current = drag else { return }
        if let preview = store.previewMoving(item: current.item, extras: current.extras, to: target) {
            current.target = target
            current.preview = preview
            withAnimation(EditDesign.reflow) { drag = current }
            MimicDragLog.write("reflow target=\(target)")
        }
    }

    private func cancelReflow() {
        pendingTarget = nil
        reflowWork?.cancel(); reflowWork = nil
    }

    private func updatePageTurn(finger: CGPoint, layout: HomeLayout) {
        let edge = EditDesign.pageTurnEdge
        let direction: Int
        if layout.dockFrame.insetBy(dx: -6, dy: -16).contains(finger) {
            direction = 0
        } else if finger.x < edge {
            direction = -1
        } else if finger.x > layout.size.width - edge {
            direction = 1
        } else {
            direction = 0
        }
        guard direction != pageTurnDirection else { return }
        stopPageTurn()
        pageTurnDirection = direction
        guard direction != 0 else { return }
        schedulePageTurn(direction: direction, layout: layout)
    }

    private func schedulePageTurn(direction: Int, layout: HomeLayout) {
        let work = DispatchWorkItem {
            turnPage(by: direction, layout: layout)
            if pageTurnDirection == direction {
                schedulePageTurn(direction: direction, layout: layout)
            }
        }
        pageTurnWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + EditDesign.pageTurnDelay, execute: work)
    }

    private func stopPageTurn() {
        pageTurnWork?.cancel(); pageTurnWork = nil
        pageTurnDirection = 0
    }

    private func turnPage(by direction: Int, layout: HomeLayout) {
        guard let current = drag else { return }
        let next = (currentPage ?? 0) + direction
        guard next >= 0 else { return }
        if next >= current.preview.pages.count {
            let lastHasOthers = current.preview.pages.last?.compactMap({ $0 }).contains { $0.id != current.item.id } ?? false
            guard next == current.preview.pages.count, lastHasOthers else { return }
        }
        withAnimation(.easeInOut(duration: 0.3)) { currentPage = next }
        MimicDragLog.write("page turn to \(next)")
        pendingTarget = nil
        movePreview(to: dropTargetOnPage(next, center: current.center, layout: layout), layout: layout)
    }

    private func dropTargetOnPage(_ page: Int, center: CGPoint, layout: HomeLayout) -> DropTarget {
        let column = Int(((center.x - layout.firstIconCenter.x) / layout.pitch.width).rounded())
        let row = Int(((center.y - layout.firstIconCenter.y) / layout.pitch.height).rounded())
        let clampedColumn = min(max(column, 0), DesktopMetrics.columns - 1)
        let clampedRow = min(max(row, 0), DesktopMetrics.rows - 1)
        return .page(page, clampedRow * DesktopMetrics.columns + clampedColumn)
    }

    // MARK: 松手落点

    private func iconReleased(itemID: String, layout: HomeLayout) {
        dragEndedAt = Date()
        guard let current = drag, current.item.id == itemID else { return }
        drop(layout: layout)
    }

    private func drop(layout: HomeLayout) {
        stopPageTurn()
        cancelReflow()
        guard var current = drag, !current.isDropping else { return }
        startDropWatchdog(itemID: current.item.id, layout: layout)
        // 落点与当前预览不一致时先对齐预览再飞过去。
        let target = dropTarget(at: current.center, layout: layout)
        if target != current.target,
           let preview = store.previewMoving(item: current.item, extras: current.extras, to: target) {
            current.target = target
            current.preview = preview
        }
        let destination = dropDestination(current, layout: layout)
        current.isDropping = true
        drag = current
        withAnimation(EditDesign.drop) { drag?.center = destination }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { commitDrop() }
        MimicDragLog.write("drop item=\(current.item.id) target=\(String(describing: current.target))")
    }

    private func dropDestination(_ current: DragState, layout: HomeLayout) -> CGPoint {
        guard let target = current.target else { return current.center }
        switch target {
        case .dock:
            let items = current.preview.dock.compactMap { $0 }
            let index = items.firstIndex(where: { $0.id == current.item.id }) ?? 0
            return layout.dockIconCenter(index: index, count: items.count)
        case .page(let page, let slot):
            return layout.slotCenter(page: page, slot: slot)
        }
    }

    private func commitDrop() {
        dropWatchdog?.cancel(); dropWatchdog = nil
        guard let current = drag else { return }
        store.commit(current.preview)
        finishDrag()
    }

    private func finishDrag() {
        drag = nil
        pendingTarget = nil
    }

    private func cancelDrag() {
        stopPageTurn()
        cancelReflow()
        dropWatchdog?.cancel(); dropWatchdog = nil
        drag = nil
    }

    /// 落点动画完成回调丢失时兜底提交，避免拖拽卡死（ZC 2.0.0.43 同款看门狗）。
    private func startDropWatchdog(itemID: String, layout: HomeLayout) {
        dropWatchdog?.cancel()
        let work = DispatchWorkItem {
            guard let current = drag, current.isDropping, current.item.id == itemID else { return }
            MimicDragLog.write("drop watchdog fired item=\(itemID)")
            commitDrop()
        }
        dropWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// 第二根手指点按图标加入堆叠（iOS 多选拖拽）。
    private func joinDrag(_ item: DesktopItem) {
        guard var current = drag, !current.isDropping, item.id != current.item.id,
              !current.extras.contains(where: { $0.id == item.id }) else { return }
        current.extras.append(item)
        if let target = current.target,
           let preview = store.previewMoving(item: current.item, extras: current.extras, to: target) {
            current.preview = preview
        }
        withAnimation(EditDesign.reflow) { drag = current }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        MimicDragLog.write("join drag item=\(item.id) stack=\(current.items.count)")
    }

    private static func pointText(_ point: CGPoint) -> String {
        String(format: "(%.0f,%.0f)", point.x, point.y)
    }

    // MARK: 打开 / 关闭应用（iOS 缩放）

    private func openApp(_ app: TestApp, frame: CGRect?) {
        guard openedApp == nil else { return }
        closeWork?.cancel(); closeWork = nil
        zoomSettleLogWork?.cancel(); zoomSettleLogWork = nil
        sourceFrame = frame ?? iconFrames["app:\(app.id)"]
        // 几何面包屑：目标帧必须等于物理屏幕 bounds；若真机仍内缩，
        // 看这行即可分辨是目标帧错还是落定进度没到 1。
        let target = AppZoomAnimation.fullScreenFrame
        MimicDragLog.write(
            "zoom open app=\(app.id) source=\(Self.rectText(sourceFrame)) "
            + "target=\(Self.rectText(target)) screen=\(Self.rectText(UIScreen.main.bounds)) "
            + "corner=\(String(format: "%.1f", AppZoomAnimation.screenCornerRadius))"
        )
        zoomProgress = 0
        openedApp = app
        DispatchQueue.main.async {
            withAnimation(store.zoomAnimationEnabled ? AppZoomAnimation.openSpring : .easeInOut(duration: 0.2)) {
                zoomProgress = 1
            }
        }
        let settleLog = DispatchWorkItem {
            let p = min(max(zoomProgress, 0), 1)
            let q = store.zoomAnimationEnabled ? AppZoomAnimation.frameProgress(p) : 1
            let settled = sourceFrame.map { Self.lerpRect($0, AppZoomAnimation.fullScreenFrame, q) }
            MimicDragLog.write(
                "zoom settled app=\(app.id) p=\(String(format: "%.3f", p)) q=\(String(format: "%.3f", q)) "
                + "frame=\(Self.rectText(settled)) target=\(Self.rectText(AppZoomAnimation.fullScreenFrame))"
            )
        }
        zoomSettleLogWork = settleLog
        DispatchQueue.main.asyncAfter(deadline: .now() + AppZoomAnimation.settleDelay + 0.2, execute: settleLog)
    }

    private static func rectText(_ rect: CGRect?) -> String {
        guard let rect else { return "nil" }
        return String(
            format: "(%.0f,%.0f,%.0fx%.0f)",
            rect.minX, rect.minY, rect.width, rect.height
        )
    }

    private func closeApp() {
        guard openedApp != nil else { return }
        closeWork?.cancel()
        zoomSettleLogWork?.cancel(); zoomSettleLogWork = nil
        withAnimation(store.zoomAnimationEnabled ? AppZoomAnimation.closeSpring : .easeInOut(duration: 0.18)) {
            zoomProgress = 0
        }
        let work = DispatchWorkItem { openedApp = nil; sourceFrame = nil }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + AppZoomAnimation.settleDelay, execute: work)
    }

    private func appZoomOverlay(_ app: TestApp, _ layout: HomeLayout, layoutOrigin: CGPoint) -> some View {
        // 目标帧 = 物理屏幕 bounds（全局坐标），与布局尺寸/安全区无关：
        // 落定后窗口四边贴齐屏幕边缘，圆角与物理屏幕圆角重合。
        // 0.3.15 用布局尺寸作目标帧，真机落定帧四边内缩（左约 18pt）。
        let full = AppZoomAnimation.fullScreenFrame
        let source = sourceFrame ?? CGRect(
            x: full.midX - layout.iconSize / 2, y: full.midY - layout.iconSize / 2,
            width: layout.iconSize, height: layout.iconSize
        )
        let p = min(max(zoomProgress, 0), 1)
        let zoom = store.zoomAnimationEnabled
        // 帧与圆角走领先曲线：边缘提前到位、落定严丝合缝全屏；
        // 圆角由图标圆角插值到屏幕圆角（iOS 同款），全程连续曲率。
        let q = zoom ? AppZoomAnimation.frameProgress(p) : 1
        let frame = zoom ? Self.lerpRect(source, full, q) : full
        let radius = Self.lerp(
            source.width * AppZoomAnimation.iconCornerRatio,
            AppZoomAnimation.screenCornerRadius,
            q
        )
        let dark = colorScheme == .dark
        let isSettings = app.id == "settings"
        let iconFinalCenter = CGPoint(
            x: full.midX,
            y: isSettings ? full.midY : full.midY + AppZoomAnimation.iconCenterYOffset
        )
        let iconCenter = CGPoint(
            x: Self.lerp(source.midX, iconFinalCenter.x, q),
            y: Self.lerp(source.midY, iconFinalCenter.y, q)
        )
        let iconSize = Self.lerp(source.width, isSettings ? 120 : AppZoomAnimation.windowIconSize, q)
        let iconOpacity = isSettings ? 1 - Self.fade(p, from: 0.4, to: 0.75) : 1
        let contentOpacity = zoom
            ? Self.fade(p, from: AppZoomAnimation.contentFadeStart, to: AppZoomAnimation.contentFadeEnd)
            : Double(p)
        // 覆盖层自带全屏容器并按全局坐标换算定位：容器原点取其实测
        // 全局原点，卡片中心 = 全局帧中心 − 容器原点，任何布局偏移
        // 都不会把落定帧带偏。窗口内容仍按全屏帧排版，内容自身的
        // 安全区内边距（如关闭按钮）不受影响。
        return GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            ZStack {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(dark ? Color.black : Color.white)
                    Group {
                        if isSettings {
                            SettingsView(store: store)
                        } else {
                            TestAppWindowContent(app: app, onClose: closeApp)
                        }
                    }
                    .frame(width: full.width, height: full.height)
                    .offset(x: full.midX - frame.midX, y: full.midY - frame.midY)
                    .opacity(contentOpacity)
                    .allowsHitTesting(p > 0.85)
                }
                .frame(width: frame.width, height: frame.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
                if zoom {
                    TestAppIcon(app: app, size: iconSize)
                        .opacity(iconOpacity)
                        .position(x: iconCenter.x - origin.x, y: iconCenter.y - origin.y)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .opacity(zoom ? 1 : Double(p))
        .contentShape(Rectangle())
        .gesture(closeDragGesture)
    }

    private var closeDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard store.zoomAnimationEnabled else { return }
                let t = value.translation.height
                if t < 0 {
                    zoomProgress = max(0, 1 + t / AppZoomAnimation.dragCloseDistance)
                }
            }
            .onEnded { value in
                if value.translation.height < -70 || value.predictedEndTranslation.height < -140 {
                    closeApp()
                } else {
                    withAnimation(AppZoomAnimation.openSpring) { zoomProgress = 1 }
                }
            }
    }

    // MARK: 插值工具

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    static func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t),
            width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t)
        )
    }

    static func fade(_ p: CGFloat, from: CGFloat, to: CGFloat) -> Double {
        Double(min(max((p - from) / (to - from), 0), 1))
    }

    static func seed(_ id: String) -> Int {
        id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

// MARK: - 编辑抖动（ZC HomeJiggle 同款：三轴正弦摆动，视图结构恒定不闪烁）

struct JiggleModifier: ViewModifier {
    let isActive: Bool
    let seed: Int
    @State private var motion = JiggleMotion.rest

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isActive)) { timeline in
            content
                .rotationEffect(.radians(motion.tilt))
                .offset(x: motion.x, y: motion.y)
                .onChange(of: timeline.date) { _, date in
                    if isActive {
                        motion = JiggleMotion(time: date.timeIntervalSinceReferenceDate, seed: seed)
                    }
                }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                withAnimation(EditDesign.jiggleSettle) { motion = .rest }
            }
        }
        .onDisappear { motion = .rest }
    }
}

struct JiggleMotion: Equatable {
    var tilt: Double
    var x: Double
    var y: Double

    static let rest = JiggleMotion(tilt: 0, x: 0, y: 0)

    init(tilt: Double, x: Double, y: Double) {
        self.tilt = tilt
        self.x = x
        self.y = y
    }

    init(time: TimeInterval, seed: Int) {
        tilt = -EditDesign.jiggleTilt * Self.swing(time + Self.start(seed, motion: 0), oneWay: EditDesign.jiggleTiltDuration)
        x = EditDesign.jiggleShift * Self.swing(time + Self.start(seed, motion: 1), oneWay: EditDesign.jiggleShiftXDuration)
        y = EditDesign.jiggleShift * Self.swing(time + Self.start(seed, motion: 2), oneWay: EditDesign.jiggleShiftYDuration)
    }

    private static func swing(_ time: Double, oneWay: Double) -> Double {
        let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.36, y: 0), endControlPoint: UnitPoint(x: 0.63, y: 1))
        let cycle = (time / oneWay).truncatingRemainder(dividingBy: 2)
        if cycle < 1 {
            return 1 - 2 * curve.value(at: cycle)
        }
        return -1 + 2 * curve.value(at: cycle - 1)
    }

    private static func start(_ seed: Int, motion: UInt64) -> Double {
        var hash = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 &+ (motion &+ 1) &* 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 31
        hash = hash &* 0x94D0_49BB_1331_11EB
        hash ^= hash >> 29
        return Double(hash % 100) / 100
    }
}

// MARK: - 减号徽章（iOS 系统同款：近白色圆 + 深色减号 + 柔和阴影，
// 圆心压在图标左上角点上；直径按图标边长比例，68pt 图标约 28pt）

struct MinusBadge: View {
    let title: String
    let diameter: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("移除\(title)", systemImage: "minus")
                .labelStyle(.iconOnly)
                .font(.system(size: diameter * 0.44, weight: .bold))
                .foregroundStyle(Color(white: 0.12))
                .frame(width: diameter, height: diameter)
                .background(Color(white: 0.94), in: .circle)
                .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1.5)
                .frame(width: EditDesign.minimumTouchSize, height: EditDesign.minimumTouchSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .transition(.scale.combined(with: .opacity))
    }
}

// MARK: - 编辑模式胶囊（ZC HomeEditCapsule 同款）

struct EditCapsule: View {
    let title: String
    let size: CGSize

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minWidth: size.width, minHeight: size.height, maxHeight: size.height)
            .modifier(EditCapsuleGlass())
            .contentShape(.hoverEffect, .capsule)
            .hoverEffect(.highlight)
            .frame(minHeight: EditDesign.minimumTouchSize)
            .contentShape(.rect)
    }
}

struct EditCapsuleGlass: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                colorScheme == .dark ? .clear.interactive() : .clear.tint(Color.white.opacity(0.12)).interactive(),
                in: .capsule
            )
        } else {
            content.background {
                Capsule().fill(Color(white: 0.067))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.12), Color(white: 0.24)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            }
        }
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

// MARK: - 应用图标（真实 App Store 图标 / iOS 系统图标仿制 / 字形回退）

enum SeedIconCache {
    private static var cache: [String: UIImage] = [:]
    static func image(_ name: String) -> UIImage? {
        if let cached = cache[name] { return cached }
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
              let image = UIImage(contentsOfFile: path) else { return nil }
        cache[name] = image
        return image
    }
}

struct TestAppIcon: View {
    let app: TestApp
    let size: Double
    var shadow = true

    var body: some View {
        let radius = size * 0.2237
        Group {
            if let iconFile = app.iconFile, let image = SeedIconCache.image(iconFile) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    }
            } else if StockIconView.stockIDs.contains(app.id) {
                StockIconView(app: app, size: size)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    }
            } else {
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
            }
        }
        .shadow(color: .black.opacity(shadow ? 0.18 : 0), radius: shadow ? 3 : 0, y: shadow ? 1.5 : 0)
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

/// iOS 系统图标仿制：SF Symbols 字形 + 官方渐变/配色，按 iOS 图标构图绘制。
struct StockIconView: View {
    let app: TestApp
    let size: Double

    static let stockIDs: Set<String> = [
        "settings", "photos", "camera", "clock", "weather", "maps",
        "notes", "calendar", "reminders", "files", "music", "appstore",
    ]

    var body: some View {
        ZStack {
            background
            artwork
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var background: some View {
        switch app.id {
        case "settings":
            LinearGradient(colors: [Color(hex: 0xF2F2F7), Color(hex: 0xC7C7CC)], startPoint: .top, endPoint: .bottom)
        case "camera":
            LinearGradient(colors: [Color(hex: 0xF2F2F7), Color(hex: 0xAEAEB2)], startPoint: .top, endPoint: .bottom)
        case "clock":
            LinearGradient(colors: [Color(hex: 0x1C1C1E), Color(hex: 0x000000)], startPoint: .top, endPoint: .bottom)
        case "weather":
            LinearGradient(colors: [Color(hex: 0x4A90D9), Color(hex: 0x1B4F9C)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "appstore":
            LinearGradient(colors: [Color(hex: 0x3EC6F3), Color(hex: 0x0A5CFF)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "maps":
            Color(hex: 0xF2F7ED)
        default:
            Color.white
        }
    }

    @ViewBuilder
    private var artwork: some View {
        switch app.id {
        case "settings":
            Image(systemName: "gearshape.fill")
                .font(.system(size: size * 0.64, weight: .regular))
                .foregroundStyle(Color(hex: 0x636366))
        case "photos":
            photosPinwheel
        case "camera":
            Image(systemName: "camera.fill")
                .font(.system(size: size * 0.58, weight: .regular))
                .foregroundStyle(Color(hex: 0x3A3A3C))
        case "clock":
            clockFace
        case "weather":
            ZStack {
                Circle()
                    .fill(Color(hex: 0xFFD60A))
                    .frame(width: size * 0.36, height: size * 0.36)
                    .offset(x: -size * 0.17, y: -size * 0.15)
                Image(systemName: "cloud.fill")
                    .font(.system(size: size * 0.60, weight: .regular))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.05, y: size * 0.13)
            }
        case "maps":
            mapsArtwork
        case "notes":
            VStack(spacing: 0) {
                LinearGradient(colors: [Color(hex: 0xFFD60A), Color(hex: 0xFFCC00)], startPoint: .top, endPoint: .bottom)
                    .frame(height: size * 0.34)
                VStack(spacing: size * 0.09) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: size * 0.02)
                            .fill(Color(hex: 0xD1D1D6))
                            .frame(width: size * 0.60, height: size * 0.045)
                    }
                }
                .padding(.top, size * 0.13)
                Spacer()
            }
        case "calendar":
            VStack(spacing: size * 0.01) {
                Text(Self.weekdayText)
                    .font(.system(size: size * 0.155, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xFF3B30))
                Text(Self.dayText)
                    .font(.system(size: size * 0.50, weight: .light))
                    .foregroundStyle(.black)
            }
        case "reminders":
            VStack(alignment: .leading, spacing: size * 0.13) {
                ForEach(Array([0xFF9500, 0x0A84FF, 0x34C759].enumerated()), id: \.offset) { _, hex in
                    HStack(spacing: size * 0.09) {
                        Circle().fill(Color(hex: UInt32(hex))).frame(width: size * 0.10, height: size * 0.10)
                        RoundedRectangle(cornerRadius: size * 0.02)
                            .fill(Color(hex: 0xC7C7CC))
                            .frame(width: size * 0.48, height: size * 0.05)
                    }
                }
            }
        case "files":
            Image(systemName: "folder.fill")
                .font(.system(size: size * 0.60, weight: .regular))
                .foregroundStyle(LinearGradient(colors: [Color(hex: 0x64D2FF), Color(hex: 0x0A84FF)], startPoint: .top, endPoint: .bottom))
        case "music":
            Image(systemName: "music.note")
                .font(.system(size: size * 0.54, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [Color(hex: 0xFC5C7D), Color(hex: 0xFA2D48)], startPoint: .top, endPoint: .bottom))
        case "appstore":
            appStoreGlyph
        default:
            Image(systemName: app.symbol)
                .font(.system(size: size * 0.52, weight: .medium))
                .foregroundStyle(Color(hex: app.glyphHex))
        }
    }

    private var photosPinwheel: some View {
        let colors: [UInt32] = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x32ADE6, 0x0A84FF, 0xBF5AF2, 0xFF6482]
        return ZStack {
            ForEach(0..<8, id: \.self) { index in
                Ellipse()
                    .fill(Color(hex: colors[index]).opacity(0.82))
                    .frame(width: size * 0.17, height: size * 0.36)
                    .offset(y: -size * 0.17)
                    .rotationEffect(.degrees(Double(index) * 45))
            }
        }
    }

    private var clockFace: some View {
        ZStack {
            Circle().fill(.white).frame(width: size * 0.80, height: size * 0.80)
            ForEach(0..<12, id: \.self) { index in
                Capsule()
                    .fill(Color.black.opacity(index % 3 == 0 ? 0.85 : 0.35))
                    .frame(width: size * 0.022, height: size * (index % 3 == 0 ? 0.075 : 0.05))
                    .offset(y: -size * 0.335)
                    .rotationEffect(.degrees(Double(index) * 30))
            }
            Capsule().fill(.black)
                .frame(width: size * 0.055, height: size * 0.23)
                .offset(y: -size * 0.085)
                .rotationEffect(.degrees(-55))
            Capsule().fill(.black)
                .frame(width: size * 0.042, height: size * 0.31)
                .offset(y: -size * 0.125)
                .rotationEffect(.degrees(60))
            Capsule().fill(Color(hex: 0xFF9500))
                .frame(width: size * 0.018, height: size * 0.38)
                .offset(y: -size * 0.11)
                .rotationEffect(.degrees(205))
            Circle().fill(.black).frame(width: size * 0.055, height: size * 0.055)
            Circle().fill(Color(hex: 0xFF9500)).frame(width: size * 0.022, height: size * 0.022)
        }
    }

    private var mapsArtwork: some View {
        ZStack {
            Ellipse().fill(Color(hex: 0xA8E063).opacity(0.75))
                .frame(width: size * 0.85, height: size * 0.55)
                .offset(x: -size * 0.28, y: -size * 0.30)
            Path { path in
                path.move(to: CGPoint(x: -size * 0.1, y: size * 0.62))
                path.addQuadCurve(to: CGPoint(x: size * 0.62, y: size * 0.30), control: CGPoint(x: size * 0.25, y: size * 0.75))
            }
            .stroke(Color(hex: 0x64D2FF), style: StrokeStyle(lineWidth: size * 0.16, lineCap: .round))
            Path { path in
                path.move(to: CGPoint(x: 0, y: size * 0.30))
                path.addLine(to: CGPoint(x: size, y: size * 0.52))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.11))
            Path { path in
                path.move(to: CGPoint(x: size * 0.62, y: 0))
                path.addLine(to: CGPoint(x: size * 0.40, y: size))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.09))
            Path { path in
                path.move(to: CGPoint(x: size * 0.18, y: size * 0.86))
                path.addLine(to: CGPoint(x: size * 0.44, y: size * 0.56))
                path.addLine(to: CGPoint(x: size * 0.66, y: size * 0.40))
            }
            .stroke(Color(hex: 0x0A84FF), style: StrokeStyle(lineWidth: size * 0.05, lineCap: .round, lineJoin: .round))
            ZStack {
                Circle().fill(Color(hex: 0xFF3B30)).frame(width: size * 0.17, height: size * 0.17)
                Circle().fill(.white).frame(width: size * 0.07, height: size * 0.07)
            }
            .offset(x: size * 0.16, y: -size * 0.10)
        }
    }

    private var appStoreGlyph: some View {
        ZStack {
            Capsule().fill(.white)
                .frame(width: size * 0.095, height: size * 0.54)
                .rotationEffect(.degrees(24))
                .offset(x: -size * 0.135)
            Capsule().fill(.white)
                .frame(width: size * 0.095, height: size * 0.54)
                .rotationEffect(.degrees(-24))
                .offset(x: size * 0.135)
            Capsule().fill(.white)
                .frame(width: size * 0.36, height: size * 0.095)
                .offset(y: size * 0.10)
        }
    }

    private static var weekdayText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "EEEE"
        return formatter.string(from: Date())
    }

    private static var dayText: String {
        String(Calendar.current.component(.day, from: Date()))
    }
}

// MARK: - 测试应用占位窗口内容（图标由缩放覆盖层 morph 呈现，此处留占位）

struct TestAppWindowContent: View {
    let app: TestApp
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            VStack(spacing: 18) {
                Color.clear
                    .frame(width: AppZoomAnimation.windowIconSize, height: AppZoomAnimation.windowIconSize)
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
    }
}
