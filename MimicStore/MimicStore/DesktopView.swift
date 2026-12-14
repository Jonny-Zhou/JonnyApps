import SwiftUI

// 桌面布局 1:1 复刻 zContainer 的主屏幕（AGPL-3.0）：参数来自 ZC 的
// HomePhoneLayout / HomeMetrics / HomeDesign——iOS 主屏幕在各机型上的实测值。
// MimicStore 与 ZC 的桌面只差内容（MimicStore 只有一个「设置」）。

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

// MARK: - 桌面度量（ZC HomeMetrics 的 iPhone 竖屏路径）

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
    let pillButtonScale: Double
    let editControlsCenterY: Double
    let editControlsInset: Double

    var iconCornerRadius: Double { iconSize * 0.26 }
    var cellHeight: Double { iconSize + 5 + 14.3 }
    var cellWidth: Double { max(pitch.width - 6, iconSize) }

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
            if isDockFlush {
                dockFrame = CGRect(x: 0, y: size.height - layout.dockHeight, width: size.width, height: layout.dockHeight)
                dockCornerRadius = 0
            } else {
                dockFrame = CGRect(
                    x: layout.dockInset,
                    y: size.height - layout.dockInset - layout.dockHeight,
                    width: size.width - layout.dockInset * 2,
                    height: layout.dockHeight
                )
                dockCornerRadius = layout.dockCornerRadius(scale: Double(UIScreen.main.scale))
            }
            dockPitch = layout.dockPitch
            pillCenter = CGPoint(x: size.width / 2, y: dockFrame.minY - layout.pillAboveDock)
            editControlsCenterY = max(safeArea.top * 0.53, 28.0 / 2 + 4)
            editControlsInset = max(size.width * (39.0 / 402.0), 16)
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
            editControlsCenterY = 16 + 25.5 / 2
            editControlsInset = max(safeArea.leading, safeArea.trailing) + 16
        }
        let cellH = iconSize + 5 + 14.3
        let lastNameBottom = firstIconCenter.y - iconSize / 2 + pitch.height * Double(DesktopMetrics.rows - 1) + cellH
        let room = min(pillCenter.y - lastNameBottom, dockFrame.minY - pillCenter.y) - 2
        pillButtonScale = min(max(room * 2 / 52, 0.5), 1)
    }

    func iconCenter(col: Int, row: Int) -> CGPoint {
        CGPoint(x: firstIconCenter.x + Double(col) * pitch.width,
                y: firstIconCenter.y + Double(row) * pitch.height)
    }

    func cellCenter(col: Int, row: Int) -> CGPoint {
        let icon = iconCenter(col: col, row: row)
        return CGPoint(x: icon.x, y: icon.y - iconSize / 2 + cellHeight / 2)
    }

    func nearestCell(_ point: CGPoint) -> (col: Int, row: Int) {
        let col = Int(((point.x - firstIconCenter.x) / pitch.width).rounded())
        let row = Int(((point.y - firstIconCenter.y) / pitch.height).rounded())
        return (min(max(col, 0), DesktopMetrics.columns - 1), min(max(row, 0), DesktopMetrics.rows - 1))
    }

    func dockIconCenter(rank: Int, count: Int) -> CGPoint {
        let offset = (Double(rank) - Double(max(count, 1) - 1) / 2) * dockPitch
        return CGPoint(x: dockFrame.midX + offset, y: dockFrame.midY)
    }

    func dockInsertion(atX x: Double, othersCount: Int) -> Int {
        var best = 0
        var bestDist = Double.greatestFiniteMagnitude
        for i in 0...othersCount {
            let cx = dockFrame.midX + (Double(i) - Double(othersCount) / 2) * dockPitch
            let d = abs(x - cx)
            if d < bestDist { bestDist = d; best = i }
        }
        return best
    }
}

// MARK: - 桌面

struct DesktopView: View {
    @StateObject private var store = DesktopStore()
    @State private var editing = false
    @State private var showSettings = false
    @State private var currentPage: Int? = 0
    @State private var dragItemID: String?
    @State private var dragOffset: CGSize = .zero
    @State private var showsPageDots = false
    @State private var dotsTask: Task<Void, Never>?
    @State private var edgeTask: Task<Void, Never>?
    @State private var edgeSide: Int = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let layout = HomeLayout(size: geo.size, safeArea: geo.safeAreaInsets)
            ZStack {
                wallpaper
                pages(layout)
                dock(layout)
                pillRow(layout)
                if editing {
                    editControls(layout)
                }
                if showSettings {
                    SettingsView(store: store) {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                            showSettings = false
                        }
                    }
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                    .zIndex(10)
                }
            }
            .coordinateSpace(name: "desktop")
        }
        .ignoresSafeArea()
        .statusBarHidden(editing)
        .modifier(StatusBarSchemeModifier(dark: !showSettings))
        .onChange(of: currentPage) { _, _ in
            flashPageDots()
        }
    }

    // MARK: 壁纸

    private var wallpaper: some View {
        Group {
            if let image = store.wallpaperImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .overlay {
                        if colorScheme == .dark {
                            Color.black.opacity(0.22)
                        }
                    }
            } else {
                DefaultWallpaperView()
            }
        }
        .ignoresSafeArea()
    }

    // MARK: 分页

    private func pages(_ layout: HomeLayout) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(0..<store.pageCount, id: \.self) { page in
                    pageView(page, layout)
                        .frame(width: layout.size.width, height: layout.size.height)
                        .id(page)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentPage)
        .scrollDisabled(dragItemID != nil)
    }

    private func pageView(_ page: Int, _ layout: HomeLayout) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if editing { setEditing(false) }
                }
                .onLongPressGesture(minimumDuration: 0.35) {
                    if !editing { setEditing(true) }
                }
            ForEach(store.items.filter { item in
                if case .grid(let p, _, _) = item.location { return p == page }
                return false
            }) { item in
                iconView(item, layout, showLabel: true)
                    .position(center(of: item, layout))
            }
        }
    }

    private func center(of item: DesktopItem, _ layout: HomeLayout) -> CGPoint {
        switch item.location {
        case .grid(_, let col, let row):
            return layout.cellCenter(col: col, row: row)
        case .dock:
            let dock = store.dockItems
            let rank = dock.firstIndex { $0.id == item.id } ?? 0
            return layout.dockIconCenter(rank: rank, count: dock.count)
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
            ForEach(store.dockItems) { item in
                iconView(item, layout, showLabel: false)
                    .position(center(of: item, layout))
            }
        }
    }

    // MARK: Dock 上方一行（搜索胶囊 / 页点 / Home 键，与 ZC 同逻辑）

    private enum PillContent { case search, pageDots, homeButton }

    private var pillContent: PillContent {
        if store.pageCount > 1 && (editing || showsPageDots || dragItemID != nil) {
            return .pageDots
        }
        if editing || (currentPage ?? 0) != 0 {
            return .homeButton
        }
        return .search
    }

    private func pillRow(_ layout: HomeLayout) -> some View {
        ZStack {
            switch pillContent {
            case .homeButton:
                HomeButtonView { goHome() }
                    .scaleEffect(layout.pillButtonScale)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            case .search, .pageDots:
                searchPill(layout)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: pillContent)
        .position(layout.pillCenter)
    }

    private func searchPill(_ layout: HomeLayout) -> some View {
        let dots = pillContent == .pageDots
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            flashPageDots()
        } label: {
            Group {
                if dots {
                    HStack(spacing: 7.67) {
                        ForEach(0..<store.pageCount, id: \.self) { page in
                            Circle()
                                .fill(page == (currentPage ?? 0) ? Color.white : Color.white.opacity(0.45))
                                .frame(width: 6.33, height: 6.33)
                        }
                    }
                } else {
                    HStack(spacing: 3.17) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 9.6, weight: .semibold))
                        Text("搜索")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(Color(white: 0.75))
                }
            }
            .frame(height: 30)
            .padding(.horizontal, dots ? 21 : 11.5)
            .modifier(DockGlass(cornerRadius: 15, capsule: true))
            .padding(.vertical, (44 - 30) / 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.25), value: dots)
    }

    private func flashPageDots() {
        dotsTask?.cancel()
        if !showsPageDots {
            withAnimation(.easeInOut(duration: 0.2)) { showsPageDots = true }
        }
        dotsTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.2)) { showsPageDots = false }
            }
        }
    }

    // MARK: 编辑模式按钮（与 ZC 同：左「编辑」右「完成」，66×28 玻璃胶囊）

    private func editControls(_ layout: HomeLayout) -> some View {
        HStack {
            Menu {
                Button {
                    setEditing(false)
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) { showSettings = true }
                } label: {
                    Label("编辑壁纸", systemImage: "photo")
                }
                Button {
                    setEditing(false)
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) { showSettings = true }
                } label: {
                    Label("打开设置", systemImage: "gearshape")
                }
            } label: {
                editCapsule("编辑")
            }
            Spacer()
            Button {
                setEditing(false)
            } label: {
                editCapsule("完成")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, layout.editControlsInset)
        .frame(width: layout.size.width)
        .position(x: layout.size.width / 2, y: layout.editControlsCenterY)
        .transition(.opacity)
    }

    private func editCapsule(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 66, height: 28)
            .modifier(DockGlass(cornerRadius: 14, capsule: true))
            .contentShape(Capsule())
    }

    // MARK: 图标

    private func iconView(_ item: DesktopItem, _ layout: HomeLayout, showLabel: Bool) -> some View {
        let isDragging = dragItemID == item.id
        return DesktopIconView(item: item, layout: layout, showLabel: showLabel, editing: editing && !reduceMotion)
            .offset(isDragging ? dragOffset : .zero)
            .scaleEffect(isDragging ? 1.12 : 1)
            .shadow(color: .black.opacity(isDragging ? 0.4 : 0), radius: isDragging ? 12 : 0, y: isDragging ? 6 : 0)
            .zIndex(isDragging ? 5 : 1)
            .onTapGesture {
                if !editing { open(item) }
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                if !editing { setEditing(true) }
            }
            .gesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .named("desktop"))
                    .onChanged { value in
                        guard editing else { return }
                        dragItemID = item.id
                        dragOffset = value.translation
                        handleEdgeTurn(value.location, layout)
                    }
                    .onEnded { value in
                        guard editing, dragItemID == item.id else { return }
                        edgeTask?.cancel()
                        edgeSide = 0
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            drop(item: item, at: value.location, layout: layout)
                            dragItemID = nil
                            dragOffset = .zero
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
            )
    }

    private func drop(item: DesktopItem, at point: CGPoint, layout: HomeLayout) {
        if layout.dockFrame.insetBy(dx: -8, dy: -8).contains(point) {
            let others = store.dockItems.filter { $0.id != item.id }.count
            store.moveToDock(itemID: item.id, insertion: layout.dockInsertion(atX: point.x, othersCount: others))
        } else {
            let cell = layout.nearestCell(point)
            store.move(itemID: item.id, to: .grid(page: currentPage ?? 0, col: cell.col, row: cell.row))
        }
    }

    private func handleEdgeTurn(_ point: CGPoint, _ layout: HomeLayout) {
        let side = point.x < 28 ? -1 : (point.x > layout.size.width - 28 ? 1 : 0)
        guard side != edgeSide else { return }
        edgeSide = side
        edgeTask?.cancel()
        guard side != 0 else { return }
        edgeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, dragItemID != nil else { return }
            let target = min(max((currentPage ?? 0) + side, 0), store.pageCount - 1)
            if target != (currentPage ?? 0) {
                withAnimation(.easeInOut(duration: 0.3)) { currentPage = target }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    // MARK: 动作

    private func open(_ item: DesktopItem) {
        if item.id == DesktopStore.settingsID {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                showSettings = true
            }
        }
    }

    private func setEditing(_ value: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) {
            editing = value
        }
        if value {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func goHome() {
        if editing {
            setEditing(false)
        } else if (currentPage ?? 0) != 0 {
            withAnimation(.easeInOut(duration: 0.3)) {
                currentPage = 0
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

// MARK: - Home 键（ZC HomeButton：52pt 玻璃圆 + AssistiveTouch 圆环）

struct HomeButtonView: View {
    let action: () -> Void
    @State private var presses = 0

    var body: some View {
        Button {
            presses += 1
            action()
        } label: {
            ZStack {
                ForEach(Array([(40.0, 0.12), (32.0, 0.22), (24.0, 0.92)].enumerated()), id: \.offset) { _, ring in
                    Circle()
                        .fill(Color.white.opacity(ring.1))
                        .frame(width: ring.0, height: ring.0)
                }
            }
            .frame(width: 52, height: 52)
            .background {
                if #available(iOS 26.0, *) {
                    Color.clear.glassEffect(.regular.tint(Color.black.opacity(0.32)).interactive(), in: .circle)
                } else {
                    Circle()
                        .fill(Color.black.opacity(0.32))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                }
            }
            .contentShape(.circle)
        }
        .buttonStyle(HomeButtonPressStyle())
        .sensoryFeedback(.impact(weight: .light), trigger: presses)
        .accessibilityLabel("主屏幕")
    }
}

struct HomeButtonPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
    }
}

// MARK: - 图标视图

struct DesktopIconView: View {
    let item: DesktopItem
    let layout: HomeLayout
    let showLabel: Bool
    let editing: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 5) {
            iconArtwork
                .frame(width: layout.iconSize, height: layout.iconSize)
                .clipShape(RoundedRectangle(cornerRadius: layout.iconCornerRadius, style: .continuous))
                .overlay {
                    ZStack {
                        RoundedRectangle(cornerRadius: layout.iconCornerRadius, style: .continuous)
                            .strokeBorder(.white.opacity(0.035), lineWidth: 1)
                        RoundedRectangle(cornerRadius: layout.iconCornerRadius, style: .continuous)
                            .strokeBorder(.white.opacity(0.035), lineWidth: 0.5)
                    }
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            if showLabel {
                Text(item.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: layout.cellWidth)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 0.5)
            }
        }
        .modifier(IconJiggle(isActive: editing, seed: jiggleSeed, anchor: showLabel ? UnitPoint(x: 0.5, y: layout.iconSize / 2 / layout.cellHeight) : .center))
    }

    private var jiggleSeed: Int {
        var hash: UInt64 = 1469598103934665603
        for byte in item.id.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(hash % 100000)
    }

    @ViewBuilder
    private var iconArtwork: some View {
        if item.id == DesktopStore.settingsID {
            SettingsArtwork(isDark: colorScheme == .dark)
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.30, green: 0.55, blue: 1.0), Color(red: 0.15, green: 0.35, blue: 0.95)],
                    startPoint: .top, endPoint: .bottom
                )
                Image(systemName: item.symbol)
                    .font(.system(size: layout.iconSize * 0.46, weight: .medium))
                    .foregroundStyle(.white)
            }
        }
    }
}

// MARK: - 设置图标（ZC HomeSettingsArtwork 的绘制版：银底 + 细齿齿轮 + 三辐轮毂）

struct SettingsArtwork: View {
    let isDark: Bool
    private static let teeth = 36

    var body: some View {
        Canvas { context, canvasSize in
            let side = canvasSize.width
            let center = CGPoint(x: side / 2, y: side / 2)
            let dark = isDark
                ? Gradient(colors: [Color(white: 0.78), Color(white: 0.56)])
                : Gradient(colors: [Color(white: 0.36), Color(white: 0.17)])
            let light = isDark
                ? Gradient(colors: [Color(white: 0.2), Color(white: 0.09)])
                : Gradient(colors: [Color(white: 0.93), Color(white: 0.7)])
            let top = CGPoint(x: side / 2, y: side * 0.08)
            let bottom = CGPoint(x: side / 2, y: side * 0.92)

            context.fill(
                Self.gear(center: center, outerRadius: side * 0.43, innerRadius: side * 0.385),
                with: .linearGradient(dark, startPoint: top, endPoint: bottom)
            )
            context.fill(Self.circle(center: center, radius: side * 0.335), with: .linearGradient(light, startPoint: top, endPoint: bottom))
            context.fill(Self.circle(center: center, radius: side * 0.3), with: .linearGradient(dark, startPoint: top, endPoint: bottom))
            context.fill(Self.circle(center: center, radius: side * 0.258), with: .linearGradient(light, startPoint: bottom, endPoint: top))

            for angle in [-90.0, 30.0, 150.0] {
                context.fill(
                    Self.spoke(center: center, angle: angle, length: side * 0.27, width: side * 0.075),
                    with: .linearGradient(dark, startPoint: top, endPoint: bottom)
                )
            }
            context.fill(Self.circle(center: center, radius: side * 0.1), with: .linearGradient(dark, startPoint: top, endPoint: bottom))
            context.fill(Self.circle(center: center, radius: side * 0.04), with: .color(Color(white: isDark ? 0.22 : 0.78)))
        }
        .background(LinearGradient(colors: isDark ? [Color(white: 0.17), Color(white: 0.05)] : [Color(white: 0.87), Color(white: 0.6)], startPoint: .top, endPoint: .bottom))
    }

    private static func circle(center: CGPoint, radius: Double) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func gear(center: CGPoint, outerRadius: Double, innerRadius: Double) -> Path {
        let step = 2 * Double.pi / Double(teeth)
        func point(_ angle: Double, _ radius: Double) -> CGPoint {
            CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
        var path = Path()
        for tooth in 0..<teeth {
            let middle = Double(tooth) * step - Double.pi / 2
            let corners = [
                point(middle - step * 0.3, innerRadius),
                point(middle - step * 0.18, outerRadius),
                point(middle + step * 0.18, outerRadius),
                point(middle + step * 0.3, innerRadius),
            ]
            if tooth == 0 {
                path.move(to: corners[0])
            } else {
                path.addLine(to: corners[0])
            }
            for corner in corners.dropFirst() {
                path.addLine(to: corner)
            }
        }
        path.closeSubpath()
        return path
    }

    private static func spoke(center: CGPoint, angle: Double, length: Double, width: Double) -> Path {
        Path(roundedRect: CGRect(x: 0, y: -width / 2, width: length, height: width), cornerRadius: width / 2)
            .applying(CGAffineTransform(rotationAngle: angle * .pi / 180))
            .applying(CGAffineTransform(translationX: center.x, y: center.y))
    }
}

// MARK: - 编辑抖动（ZC HomeJiggle 的运动参数）

struct IconJiggle: ViewModifier {
    let isActive: Bool
    let seed: Int
    var anchor = UnitPoint.center
    @State private var motion = JiggleMotion.rest

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isActive)) { timeline in
            content
                .rotationEffect(.radians(motion.tilt), anchor: anchor)
                .offset(x: motion.x, y: motion.y)
                .onChange(of: timeline.date) { _, date in
                    if isActive {
                        motion = JiggleMotion(time: date.timeIntervalSinceReferenceDate, seed: seed)
                    }
                }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                withAnimation(.easeOut(duration: 0.3)) {
                    motion = .rest
                }
            }
        }
        .onDisappear {
            motion = .rest
        }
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
        tilt = -0.03 * Self.swing(time + Self.start(seed, motion: 0), oneWay: 0.128)
        x = 0.4 * Self.swing(time + Self.start(seed, motion: 1), oneWay: 0.134)
        y = 0.4 * Self.swing(time + Self.start(seed, motion: 2), oneWay: 0.142)
    }

    private static func swing(_ time: Double, oneWay: Double) -> Double {
        let cycle = (time / oneWay).truncatingRemainder(dividingBy: 2)
        let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.36, y: 0), endControlPoint: UnitPoint(x: 0.63, y: 1))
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

// MARK: - 默认壁纸

struct DefaultWallpaperView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.12, blue: 0.38),
                    Color(red: 0.22, green: 0.20, blue: 0.55),
                    Color(red: 0.05, green: 0.35, blue: 0.45)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color(red: 0.45, green: 0.35, blue: 0.95).opacity(0.55))
                .frame(width: 420, height: 420)
                .blur(radius: 90)
                .offset(x: -120, y: -260)
            Circle()
                .fill(Color(red: 0.10, green: 0.75, blue: 0.80).opacity(0.45))
                .frame(width: 380, height: 380)
                .blur(radius: 90)
                .offset(x: 140, y: 300)
        }
    }
}
