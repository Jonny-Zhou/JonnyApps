import SwiftUI

// 桌面（0.3.13）：壁纸、分页桌面、页点、悬浮 Dock、编辑模式自由拖放、
// 文件夹（液态玻璃）、iOS 式应用打开/关闭缩放动画。
// 布局参数沿用 0.3.8/0.3.9 的 ZC 实测表（HomePhoneLayout / HomeMetrics）。

// MARK: - iOS 式应用打开/关闭缩放动画参数

/// 图标原位放大为全屏窗口、关闭时精确收回图标原位（与 iOS 主屏幕启动动画同款几何）：
/// 容器从图标帧插值到全屏（全程不透明，桌面在后方缩到 0.95 并变暗），
/// 图标图样滑向窗口内图标位，窗口内容在扩张后段淡入；关闭完全逆序。
enum AppZoomAnimation {
    static let openSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let closeSpring = Animation.spring(response: 0.40, dampingFraction: 0.88)
    /// 关闭动画落定后才卸载窗口（与 spring 时长匹配，避免半途消失）。
    static let settleDelay: TimeInterval = 0.46
    static let desktopScale: CGFloat = 0.95
    static let desktopDim: Double = 0.28
    /// 窗口内图标尺寸与相对屏幕中心的纵向偏移（与 TestAppWindowContent 的占位一致）。
    static let windowIconSize: CGFloat = 88
    static let iconCenterYOffset: CGFloat = -45
    /// 窗口内容淡入区间（进度 0…1）。
    static let contentFadeStart: CGFloat = 0.45
    static let contentFadeEnd: CGFloat = 0.85
    /// 上滑关闭时拖满该距离即完全收回。
    static let dragCloseDistance: CGFloat = 320
    /// 文件夹面板圆角与桌面模糊。
    static let folderPanelRadius: CGFloat = 38
    static let folderDesktopBlur: CGFloat = 9
}

/// 各桌面条目（应用/文件夹）在根坐标系中的帧（缩放动画的起终点、拖拽命中）。
struct IconFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 文件夹内应用格在根坐标系中的帧（从文件夹打开应用时的缩放起点、拖拽命中）。
struct FolderCellFramePreferenceKey: PreferenceKey {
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

    func slotCenter(page: Int, slot: Int) -> CGPoint {
        let column = slot % DesktopMetrics.columns
        let row = slot / DesktopMetrics.columns
        return CGPoint(
            x: firstIconCenter.x + Double(column) * pitch.width,
            y: firstIconCenter.y + Double(row) * pitch.height
        )
    }

    func dockSlotCenter(_ index: Int) -> CGPoint {
        CGPoint(
            x: dockFrame.midX + (Double(index) - Double(DesktopMetrics.dockSlots - 1) / 2) * dockPitch,
            y: dockFrame.midY
        )
    }

    func center(of target: DropTarget) -> CGPoint {
        switch target {
        case .dock(let i): return dockSlotCenter(i)
        case .page(let p, let s): return slotCenter(page: p, slot: s)
        }
    }
}

// MARK: - 拖拽状态

struct DragState {
    var item: DesktopItem
    var source: DragSource
    var location: CGPoint
}

// MARK: - 桌面

struct DesktopView: View {
    @StateObject private var store = DesktopStore()
    @State private var currentPage: Int? = 0
    @State private var openedApp: TestApp?
    @State private var openedFolderID: String?
    @State private var iconFrames: [String: CGRect] = [:]
    @State private var folderCellFrames: [String: CGRect] = [:]
    @State private var sourceFrame: CGRect?
    @State private var folderSourceFrame: CGRect?
    @State private var zoomProgress: CGFloat = 0
    @State private var folderProgress: CGFloat = 0
    @State private var editing = false
    @State private var drag: DragState?
    @State private var dragInvalid = false
    @State private var hoverTarget: DropTarget?
    @State private var folderHover = false
    @State private var hoverFolderIndex: Int?
    @State private var folderPage: Int? = 0
    @State private var folderNameDraft = ""
    @State private var closeWork: DispatchWorkItem?
    @State private var folderCloseWork: DispatchWorkItem?
    @State private var folderHoverWork: DispatchWorkItem?
    @State private var edgeWork: DispatchWorkItem?
    @State private var edgeDirection = 0
    @State private var editEnteredAt = Date.distantPast
    @Environment(\.colorScheme) private var colorScheme

    static let rootSpace = "DesktopRoot"
    private static let safeAreaSpace = "DesktopSafeArea"

    var body: some View {
        // 与 ZC 一致：外层 reader 留在安全区内，内层铺满屏幕，insets 由
        // 两者的帧差算出。直接在 ignoresSafeArea 的 reader 里读
        // safeAreaInsets 会全为 0（Dock 被误判贴底）。
        GeometryReader { safeArea in
            GeometryReader { screen in
                let insets = Self.insets(of: safeArea.size, within: screen.frame(in: .named(Self.safeAreaSpace)))
                let layout = HomeLayout(size: screen.size, safeArea: insets)
                ZStack {
                    Color.clear
                        .ignoresSafeArea()
                    desktopGroup(layout)
                    Color.black.opacity(desktopDimOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                    if let folderID = openedFolderID, let folder = store.folder(id: folderID) {
                        folderOverlay(folder, layout)
                            .zIndex(8)
                    }
                    if let app = openedApp {
                        appZoomOverlay(app, layout)
                            .zIndex(10)
                    }
                    if let drag {
                        draggedIcon(drag, layout)
                            .zIndex(30)
                    }
                    if editing {
                        doneButton(topInset: insets.top)
                            .zIndex(40)
                    }
                }
                .coordinateSpace(.named(Self.rootSpace))
                .onPreferenceChange(IconFramePreferenceKey.self) { iconFrames = $0 }
                .onPreferenceChange(FolderCellFramePreferenceKey.self) { folderCellFrames = $0 }
                .gesture(rootDragGesture(layout), including: editing ? .all : .none)
                .onChange(of: store.pageCount) { _, count in
                    if let page = currentPage, page >= count { currentPage = count - 1 }
                }
            }
            .ignoresSafeArea()
        }
        .coordinateSpace(.named(Self.safeAreaSpace))
        .preferredColorScheme(store.appearanceMode.colorScheme)
        .modifier(StatusBarSchemeModifier(dark: openedApp == nil || colorScheme == .dark))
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
        let zoom = store.zoomAnimationEnabled ? AppZoomAnimation.desktopDim * Double(zoomProgress) : 0
        let folder = 0.30 * Double(folderProgress)
        return max(zoom, folder)
    }

    private var desktopScaleFactor: CGFloat {
        let zoom: CGFloat = store.zoomAnimationEnabled ? 1 - (1 - AppZoomAnimation.desktopScale) * zoomProgress : 1
        let folder: CGFloat = 1 - 0.03 * folderProgress
        return min(zoom, folder)
    }

    // MARK: 桌面组（壁纸 + 分页 + Dock + 页点）

    private func desktopGroup(_ layout: HomeLayout) -> some View {
        Group {
            wallpaper
            pages(layout)
            dock(layout)
            pageDots(layout)
        }
        .scaleEffect(desktopScaleFactor)
        .blur(radius: AppZoomAnimation.folderDesktopBlur * folderProgress)
        .allowsHitTesting(openedApp == nil && openedFolderID == nil)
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
    }

    // MARK: 分页（槽位自由摆放）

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
        .scrollDisabled(editing || openedFolderID != nil || openedApp != nil)
    }

    private func pageContent(_ page: Int, _ layout: HomeLayout) -> some View {
        let slots = page < store.pages.count ? store.pages[page] : []
        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { if editing { exitEditMode() } }
                .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
            ForEach(0..<DesktopMetrics.slotsPerPage, id: \.self) { slot in
                let center = layout.slotCenter(page: page, slot: slot)
                if slot < slots.count, let item = slots[slot] {
                    itemCell(item, source: .page(page, slot), target: .page(page, slot), layout: layout)
                        .position(x: center.x, y: center.y + 9)
                } else if editing, hoverTarget == .page(page, slot), drag != nil {
                    RoundedRectangle(cornerRadius: layout.iconSize * 0.2237, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.4), lineWidth: 1.5)
                        .frame(width: layout.iconSize, height: layout.iconSize)
                        .position(center)
                }
            }
        }
    }

    // MARK: Dock

    private func dock(_ layout: HomeLayout) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: layout.dockCornerRadius, style: .continuous)
                .fill(.clear)
                .frame(width: layout.dockFrame.width, height: layout.dockFrame.height)
                .modifier(DockGlass(cornerRadius: layout.dockCornerRadius))
                .position(x: layout.dockFrame.midX, y: layout.dockFrame.midY)
                .onTapGesture { if editing { exitEditMode() } }
            ForEach(0..<DesktopMetrics.dockSlots, id: \.self) { index in
                let center = layout.dockSlotCenter(index)
                if index < store.dock.count, let item = store.dock[index] {
                    dockCell(item, index: index, layout: layout)
                        .position(center)
                } else if editing, hoverTarget == .dock(index), drag != nil {
                    RoundedRectangle(cornerRadius: layout.iconSize * 0.2237, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.4), lineWidth: 1.5)
                        .frame(width: layout.iconSize, height: layout.iconSize)
                        .position(center)
                }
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

    // MARK: 条目格（网格 / Dock）

    private func itemCell(_ item: DesktopItem, source: DragSource, target: DropTarget, layout: HomeLayout) -> some View {
        let isDragged = drag?.item.id == item.id
        let isHover = hoverTarget == target && drag != nil && !isDragged
        return VStack(spacing: 5) {
            itemIcon(item, layout: layout, isHover: isHover)
                .background(frameReporter(item.id))
            Text(item.displayName)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .lineLimit(1)
        }
        .frame(width: layout.pitch.width)
        .opacity(cellOpacity(item, isDragged: isDragged))
        .modifier(JiggleModifier(enabled: editing && !isDragged, seed: Self.seed(item.id)))
        .contentShape(Rectangle())
        .onTapGesture { tapItem(item) }
        .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
    }

    private func dockCell(_ item: DesktopItem, index: Int, layout: HomeLayout) -> some View {
        let target = DropTarget.dock(index)
        let isDragged = drag?.item.id == item.id
        let isHover = hoverTarget == target && drag != nil && !isDragged
        return itemIcon(item, layout: layout, isHover: isHover)
            .background(frameReporter(item.id))
            .opacity(cellOpacity(item, isDragged: isDragged))
            .modifier(JiggleModifier(enabled: editing && !isDragged, seed: Self.seed(item.id)))
            .contentShape(Rectangle())
            .onTapGesture { tapItem(item) }
            .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
    }

    private func cellOpacity(_ item: DesktopItem, isDragged: Bool) -> Double {
        if isDragged { return 0 }
        if let openedApp, item.appID == openedApp.id {
            return max(0, 1 - Double(zoomProgress) * 3)
        }
        if let openedFolderID, item.id == openedFolderID {
            return max(0, 1 - Double(folderProgress) * 3)
        }
        return 1
    }

    @ViewBuilder
    private func itemIcon(_ item: DesktopItem, layout: HomeLayout, isHover: Bool) -> some View {
        if isHover, folderHover, let targetApp = item.appID, let draggedApp = drag?.item.appID {
            FolderTileView(apps: [targetApp, draggedApp], size: layout.iconSize)
                .scaleEffect(1.12)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: folderHover)
        } else if item.isFolder {
            FolderTileView(apps: item.folderApps ?? [], size: layout.iconSize)
                .scaleEffect(isHover ? 1.08 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isHover)
        } else if let app = item.app {
            TestAppIcon(app: app, size: layout.iconSize)
                .scaleEffect(isHover ? 1.06 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isHover)
        }
    }

    private func frameReporter(_ itemID: String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(key: IconFramePreferenceKey.self, value: [itemID: geo.frame(in: .named(Self.rootSpace))])
        }
    }

    private func draggedIcon(_ drag: DragState, _ layout: HomeLayout) -> some View {
        Group {
            if drag.item.isFolder {
                FolderTileView(apps: drag.item.folderApps ?? [], size: layout.iconSize * 1.08)
            } else if let app = drag.item.app {
                TestAppIcon(app: app, size: layout.iconSize * 1.08)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .position(drag.location)
        .allowsHitTesting(false)
    }

    private func doneButton(topInset: CGFloat) -> some View {
        Button {
            exitEditMode()
        } label: {
            Text("完成")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .modifier(DockGlass(cornerRadius: 16, capsule: true))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, topInset + 10)
        .padding(.trailing, 16)
    }

    // MARK: 编辑模式

    private func enterEditMode() {
        editEnteredAt = Date()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { editing = true }
    }

    private func exitEditMode() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { editing = false }
        endDrag()
    }

    private func tapItem(_ item: DesktopItem) {
        // 长按进入编辑的同一次触摸可能连带触发点按，短窗口内忽略。
        guard Date().timeIntervalSince(editEnteredAt) > 0.35 else { return }
        if editing {
            if item.isFolder { openFolder(item.id, sourceFrame: iconFrames[item.id]) }
            return
        }
        if item.isFolder {
            openFolder(item.id, sourceFrame: iconFrames[item.id])
        } else if let app = item.app {
            openApp(app, frame: iconFrames[item.id])
        }
    }

    // MARK: 打开 / 关闭应用（iOS 缩放）

    private func openApp(_ app: TestApp, frame: CGRect?) {
        guard openedApp == nil else { return }
        closeWork?.cancel(); closeWork = nil
        folderCloseWork?.cancel(); folderCloseWork = nil
        openedFolderID = nil
        folderProgress = 0
        sourceFrame = frame ?? folderCellFrames[app.id] ?? iconFrames["app:\(app.id)"]
        zoomProgress = 0
        openedApp = app
        DispatchQueue.main.async {
            withAnimation(store.zoomAnimationEnabled ? AppZoomAnimation.openSpring : .easeInOut(duration: 0.2)) {
                zoomProgress = 1
            }
        }
    }

    private func closeApp() {
        guard openedApp != nil else { return }
        closeWork?.cancel()
        withAnimation(store.zoomAnimationEnabled ? AppZoomAnimation.closeSpring : .easeInOut(duration: 0.18)) {
            zoomProgress = 0
        }
        let work = DispatchWorkItem { openedApp = nil; sourceFrame = nil }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + AppZoomAnimation.settleDelay, execute: work)
    }

    private func appZoomOverlay(_ app: TestApp, _ layout: HomeLayout) -> some View {
        let full = CGRect(origin: .zero, size: layout.size)
        let source = sourceFrame ?? CGRect(
            x: full.midX - layout.iconSize / 2, y: full.midY - layout.iconSize / 2,
            width: layout.iconSize, height: layout.iconSize
        )
        let p = min(max(zoomProgress, 0), 1)
        let zoom = store.zoomAnimationEnabled
        let frame = zoom ? Self.lerpRect(source, full, p) : full
        let radius = zoom ? Self.lerp(source.width * 0.2237, 0, p) : 0
        let dark = colorScheme == .dark
        let isSettings = app.id == "settings"
        let iconFinalCenter = CGPoint(
            x: full.midX,
            y: isSettings ? full.midY : full.midY + AppZoomAnimation.iconCenterYOffset
        )
        let iconCenter = CGPoint(
            x: Self.lerp(source.midX, iconFinalCenter.x, p),
            y: Self.lerp(source.midY, iconFinalCenter.y, p)
        )
        let iconSize = Self.lerp(source.width, isSettings ? 120 : AppZoomAnimation.windowIconSize, p)
        let iconOpacity = isSettings ? 1 - Self.fade(p, from: 0.4, to: 0.75) : 1
        let contentOpacity = zoom
            ? Self.fade(p, from: AppZoomAnimation.contentFadeStart, to: AppZoomAnimation.contentFadeEnd)
            : Double(p)
        return ZStack {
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
            .position(x: frame.midX, y: frame.midY)
            if zoom {
                TestAppIcon(app: app, size: iconSize)
                    .opacity(iconOpacity)
                    .position(iconCenter)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: full.width, height: full.height)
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

    // MARK: 文件夹打开 / 关闭

    private func openFolder(_ folderID: String, sourceFrame frame: CGRect?) {
        guard openedApp == nil, let folder = store.folder(id: folderID) else { return }
        folderCloseWork?.cancel(); folderCloseWork = nil
        openedFolderID = folderID
        folderSourceFrame = frame ?? iconFrames[folderID]
        folderPage = 0
        folderNameDraft = folder.folderName ?? "文件夹"
        folderProgress = 0
        DispatchQueue.main.async {
            withAnimation(AppZoomAnimation.openSpring) { folderProgress = 1 }
        }
    }

    private func closeFolder(animated: Bool = true) {
        guard openedFolderID != nil else { return }
        folderCloseWork?.cancel()
        if animated {
            withAnimation(AppZoomAnimation.closeSpring) { folderProgress = 0 }
            let work = DispatchWorkItem { openedFolderID = nil; folderSourceFrame = nil }
            folderCloseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + AppZoomAnimation.settleDelay, execute: work)
        } else {
            openedFolderID = nil
            folderProgress = 0
            folderSourceFrame = nil
        }
    }

    private func folderPanelRect(_ layout: HomeLayout, appCount: Int) -> CGRect {
        let width = min(layout.size.width * 0.86, 380)
        let cellWidth = (width - 40) / 3
        let cellHeight = cellWidth + 22
        let rows = max(1, min(3, Int(ceil(Double(max(appCount, 1)) / 3))))
        let height = 66 + cellHeight * Double(rows) + 30
        return CGRect(
            x: (layout.size.width - width) / 2,
            y: (layout.size.height - height) / 2 - 24,
            width: width, height: height
        )
    }

    private func folderOverlay(_ folder: DesktopItem, _ layout: HomeLayout) -> some View {
        let apps = folder.folderApps ?? []
        let panel = folderPanelRect(layout, appCount: apps.count)
        let source = folderSourceFrame ?? panel
        let p = min(max(folderProgress, 0), 1)
        let frame = Self.lerpRect(source, panel, p)
        let radius = Self.lerp(source.width * 0.2237, AppZoomAnimation.folderPanelRadius, p)
        return ZStack {
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture { closeFolder() }
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.clear)
                    .modifier(FolderGlass(cornerRadius: radius))
                folderContent(folder, panel: panel, layout: layout)
                    .frame(width: panel.width, height: panel.height)
                    .offset(x: panel.midX - frame.midX, y: panel.midY - frame.midY)
                    .opacity(Self.fade(p, from: 0.35, to: 0.8))
                    .allowsHitTesting(p > 0.8)
                FolderTileView(apps: apps, size: frame.width)
                    .opacity(1 - Self.fade(p, from: 0.25, to: 0.5))
                    .allowsHitTesting(false)
            }
            .frame(width: frame.width, height: frame.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            .position(x: frame.midX, y: frame.midY)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: apps.count)
    }

    private func folderContent(_ folder: DesktopItem, panel: CGRect, layout: HomeLayout) -> some View {
        let apps = folder.folderApps ?? []
        let pageCount = max(1, Int(ceil(Double(apps.count) / 9)))
        let cellWidth = (panel.width - 40) / 3
        return VStack(spacing: 6) {
            Group {
                if editing {
                    TextField("文件夹", text: $folderNameDraft)
                        .font(.system(size: 20, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .onSubmit { store.renameFolder(id: folder.id, name: folderNameDraft) }
                } else {
                    Text(folder.folderName ?? "文件夹")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(height: 30)
            .padding(.top, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(0..<pageCount, id: \.self) { page in
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.fixed(cellWidth), spacing: 0), count: 3),
                            spacing: 14
                        ) {
                            ForEach(0..<9, id: \.self) { slot in
                                let index = page * 9 + slot
                                if index < apps.count, let app = TestAppCatalog.app(apps[index]) {
                                    folderCell(app, folderID: folder.id, index: index, cellWidth: cellWidth, layout: layout)
                                } else {
                                    Color.clear.frame(width: cellWidth, height: cellWidth + 22)
                                }
                            }
                        }
                        .frame(width: panel.width - 40)
                        .id(page)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $folderPage)
            .scrollDisabled(editing)
            if pageCount > 1 {
                HStack(spacing: 6) {
                    ForEach(0..<pageCount, id: \.self) { page in
                        Circle()
                            .fill(page == (folderPage ?? 0) ? Color.white : Color.white.opacity(0.4))
                            .frame(width: 6, height: 6)
                    }
                }
                .frame(height: 14)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func folderCell(_ app: TestApp, folderID: String, index: Int, cellWidth: CGFloat, layout: HomeLayout) -> some View {
        let isDragged = drag?.item.appID == app.id && drag?.source == .folder(folderID, index)
        let isHover = hoverFolderIndex == index && drag != nil && !isDragged
        return VStack(spacing: 4) {
            TestAppIcon(app: app, size: min(layout.iconSize, cellWidth - 18))
                .scaleEffect(isHover ? 1.08 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isHover)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: FolderCellFramePreferenceKey.self, value: [app.id: geo.frame(in: .named(Self.rootSpace))])
                    }
                )
            Text(app.name)
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                .lineLimit(1)
        }
        .frame(width: cellWidth, height: cellWidth + 22)
        .opacity(isDragged ? 0 : 1)
        .modifier(JiggleModifier(enabled: editing && !isDragged, seed: Self.seed(app.id)))
        .contentShape(Rectangle())
        .onTapGesture {
            guard !editing, Date().timeIntervalSince(editEnteredAt) > 0.35 else { return }
            openApp(app, frame: folderCellFrames[app.id])
        }
        .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
    }

    // MARK: 根拖拽（编辑模式）

    private func rootDragGesture(_ layout: HomeLayout) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.rootSpace))
            .onChanged { value in
                guard editing, openedApp == nil else { return }
                if drag == nil && !dragInvalid {
                    if let hit = hitTest(value.startLocation) {
                        drag = DragState(item: hit.item, source: hit.source, location: value.location)
                    } else {
                        dragInvalid = true
                    }
                }
                guard var current = drag else { return }
                current.location = value.location
                drag = current
                updateHover(value.location, layout)
            }
            .onEnded { value in
                defer { dragInvalid = false }
                guard editing, let current = drag else { return }
                handleDrop(current, at: value.location, layout)
            }
    }

    private func hitTest(_ point: CGPoint) -> (item: DesktopItem, source: DragSource)? {
        if let folderID = openedFolderID, let folder = store.folder(id: folderID) {
            let apps = folder.folderApps ?? []
            for (index, appID) in apps.enumerated() {
                if let frame = folderCellFrames[appID], frame.insetBy(dx: -6, dy: -6).contains(point) {
                    return (DesktopItem.app(appID), .folder(folderID, index))
                }
            }
            return nil
        }
        for (itemID, frame) in iconFrames where frame.insetBy(dx: -6, dy: -6).contains(point) {
            for i in store.dock.indices where store.dock[i]?.id == itemID {
                return (store.dock[i]!, .dock(i))
            }
            for p in store.pages.indices {
                for s in store.pages[p].indices where store.pages[p][s]?.id == itemID {
                    return (store.pages[p][s]!, .page(p, s))
                }
            }
        }
        return nil
    }

    private func dropTarget(at location: CGPoint, _ layout: HomeLayout) -> DropTarget? {
        if layout.dockFrame.insetBy(dx: -6, dy: -16).contains(location) {
            var best: (index: Int, distance: Double)?
            for i in 0..<DesktopMetrics.dockSlots {
                let distance = abs(location.x - layout.dockSlotCenter(i).x)
                if best == nil || distance < best!.distance { best = (i, distance) }
            }
            if let best, best.distance < layout.dockPitch * 0.62 { return .dock(best.index) }
            return nil
        }
        let columnFloat = (location.x - layout.firstIconCenter.x) / layout.pitch.width
        let rowFloat = (location.y - layout.firstIconCenter.y) / layout.pitch.height
        let column = Int(columnFloat.rounded())
        let row = Int(rowFloat.rounded())
        guard (0..<DesktopMetrics.columns).contains(column), (0..<DesktopMetrics.rows).contains(row) else { return nil }
        let center = layout.slotCenter(page: currentPage ?? 0, slot: row * DesktopMetrics.columns + column)
        guard abs(location.x - center.x) < layout.pitch.width * 0.58,
              abs(location.y - center.y) < layout.pitch.height * 0.58 else { return nil }
        return .page(currentPage ?? 0, row * DesktopMetrics.columns + column)
    }

    private func folderIndex(at location: CGPoint, panel: CGRect, appCount: Int) -> Int? {
        let cellWidth = (panel.width - 40) / 3
        let cellHeight = cellWidth + 22
        let gridOrigin = CGPoint(x: panel.minX + 20, y: panel.minY + 66)
        let column = Int(((location.x - gridOrigin.x) / cellWidth).rounded(.down))
        let row = Int(((location.y - gridOrigin.y) / cellHeight).rounded(.down))
        guard (0..<3).contains(column), (0..<3).contains(row) else { return nil }
        let index = (folderPage ?? 0) * 9 + row * 3 + column
        return min(index, appCount)
    }

    private func updateHover(_ location: CGPoint, _ layout: HomeLayout) {
        guard let current = drag else { return }
        if let folderID = openedFolderID, let folder = store.folder(id: folderID) {
            let panel = folderPanelRect(layout, appCount: (folder.folderApps ?? []).count)
            if panel.insetBy(dx: -24, dy: -24).contains(location) {
                hoverFolderIndex = folderIndex(at: location, panel: panel, appCount: (folder.folderApps ?? []).count)
                hoverTarget = nil
                folderHover = false
                folderHoverWork?.cancel(); folderHoverWork = nil
                return
            }
            // 拖出面板：关文件夹，转桌面拖拽。
            closeFolder(animated: false)
            hoverFolderIndex = nil
        }
        let target = dropTarget(at: location, layout)
        if target != hoverTarget {
            hoverTarget = target
            folderHover = false
            folderHoverWork?.cancel(); folderHoverWork = nil
        }
        if let target, let occupant = store.item(at: target), occupant.id != current.item.id, current.item.appID != nil {
            let center = layout.center(of: target)
            let distance = hypot(location.x - center.x, location.y - center.y)
            if distance < layout.iconSize * 0.55 {
                if folderHoverWork == nil && !folderHover {
                    let work = DispatchWorkItem { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { folderHover = true } }
                    folderHoverWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
                }
            } else {
                folderHoverWork?.cancel(); folderHoverWork = nil
                if folderHover { folderHover = false }
            }
        } else {
            folderHoverWork?.cancel(); folderHoverWork = nil
            if folderHover { folderHover = false }
        }
        let direction = location.x < 26 ? -1 : (location.x > layout.size.width - 26 ? 1 : 0)
        if direction != edgeDirection {
            edgeDirection = direction
            edgeWork?.cancel(); edgeWork = nil
            if direction != 0 {
                let work = DispatchWorkItem {
                    let page = currentPage ?? 0
                    if direction < 0, page > 0 {
                        withAnimation(.easeInOut(duration: 0.3)) { currentPage = page - 1 }
                    } else if direction > 0 {
                        store.ensurePage(page + 1)
                        withAnimation(.easeInOut(duration: 0.3)) { currentPage = page + 1 }
                    }
                    edgeDirection = 0
                }
                edgeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
            }
        }
    }

    private func handleDrop(_ current: DragState, at location: CGPoint, _ layout: HomeLayout) {
        if let folderID = openedFolderID, case .folder(let sourceFolder, let fromIndex) = current.source, sourceFolder == folderID,
           let folder = store.folder(id: folderID) {
            let panel = folderPanelRect(layout, appCount: (folder.folderApps ?? []).count)
            if panel.insetBy(dx: -24, dy: -24).contains(location) {
                if let to = hoverFolderIndex {
                    store.reorderInFolder(folderID: folderID, from: fromIndex, to: to)
                }
                endDrag()
                return
            }
        }
        guard let target = dropTarget(at: location, layout) else {
            snapBack(current, layout)
            return
        }
        let occupant = store.item(at: target)
        if let occupant, occupant.id != current.item.id {
            if occupant.isFolder, current.item.appID != nil {
                store.addToFolder(current.item, from: current.source, folderID: occupant.id)
                endDrag()
                return
            }
            if folderHover, let occupantApp = occupant.appID, current.item.appID != nil {
                let frame = iconFrames[occupant.id]
                if let folderID = store.createFolder(at: target, targetAppID: occupantApp, dragged: current.item, from: current.source) {
                    endDrag()
                    openFolder(folderID, sourceFrame: frame)
                    return
                }
            }
        }
        store.move(current.item, from: current.source, to: target)
        endDrag()
    }

    private func snapBack(_ current: DragState, _ layout: HomeLayout) {
        let center: CGPoint
        switch current.source {
        case .dock, .page:
            center = current.source.target.map { layout.center(of: $0) } ?? current.location
        case .folder:
            center = current.item.appID.flatMap { folderCellFrames[$0] }.map { CGPoint(x: $0.midX, y: $0.midY) } ?? current.location
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag?.location = center }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            if drag?.item.id == current.item.id { endDrag() }
        }
    }

    private func endDrag() {
        drag = nil
        hoverTarget = nil
        folderHover = false
        hoverFolderIndex = nil
        folderHoverWork?.cancel(); folderHoverWork = nil
        edgeWork?.cancel(); edgeWork = nil
        edgeDirection = 0
        if let folderID = openedFolderID, store.folder(id: folderID) == nil {
            openedFolderID = nil
            folderProgress = 0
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

// MARK: - 编辑抖动

struct JiggleModifier: ViewModifier {
    let enabled: Bool
    let seed: Int
    func body(content: Content) -> some View {
        if enabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                content.rotationEffect(.degrees(
                    sin(context.date.timeIntervalSinceReferenceDate * 21 + Double(seed % 9)) * 1.35
                ))
            }
        } else {
            content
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

// MARK: - 文件夹液态玻璃（iOS 26 glassEffect / 低版本毛玻璃回退）

struct FolderGlass: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                colorScheme == .dark ? .regular : .regular.tint(Color.white.opacity(0.18)),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            content.background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.35), lineWidth: 0.8)
                    )
            }
        }
    }
}

// MARK: - 文件夹图标（玻璃底 + 3×3 迷你图标）

struct FolderTileView: View {
    let apps: [String]
    let size: Double

    var body: some View {
        let radius = size * 0.2237
        let cell = size * 0.235
        let spacing = size * 0.045
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.clear)
                .modifier(FolderGlass(cornerRadius: radius))
            VStack(spacing: spacing) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<3, id: \.self) { column in
                            let index = row * 3 + column
                            if index < apps.count, let app = TestAppCatalog.app(apps[index]) {
                                TestAppIcon(app: app, size: cell, shadow: false)
                            } else {
                                Color.clear.frame(width: cell, height: cell)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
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
