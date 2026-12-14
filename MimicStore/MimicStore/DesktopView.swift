import SwiftUI

// MARK: - 布局计算

struct DesktopLayout {
    let width: CGFloat
    let height: CGFloat
    let statusHeight: CGFloat
    let bottomInset: CGFloat

    let marginX: CGFloat = 18
    let dockHeight: CGFloat = 86
    let dockMarginX: CGFloat = 14
    let homeButtonWidth: CGFloat = 64

    var gridTop: CGFloat { statusHeight + 14 }
    var dockTop: CGFloat { height - bottomInset - 8 - dockHeight }
    var dotsHeight: CGFloat { 22 }
    var gridBottom: CGFloat { dockTop - dotsHeight - 2 }
    var cellWidth: CGFloat { (width - marginX * 2) / CGFloat(DesktopMetrics.columns) }
    var cellHeight: CGFloat { (gridBottom - gridTop) / CGFloat(DesktopMetrics.rows) }
    var iconSize: CGFloat { min(64, min(cellWidth, cellHeight) * 0.66) }

    var dockX: CGFloat { dockMarginX }
    var dockWidth: CGFloat { width - dockMarginX * 2 }
    var slotsX: CGFloat { dockX + 10 }
    var slotWidth: CGFloat { (dockWidth - homeButtonWidth - 20) / CGFloat(DesktopMetrics.dockSlots) }
    var homeButtonCenterX: CGFloat { dockX + dockWidth - homeButtonWidth / 2 - 4 }

    func gridCenter(col: Int, row: Int) -> CGPoint {
        CGPoint(x: marginX + cellWidth * (CGFloat(col) + 0.5),
                y: gridTop + cellHeight * (CGFloat(row) + 0.5))
    }

    func dockCenter(slot: Int) -> CGPoint {
        CGPoint(x: slotsX + slotWidth * (CGFloat(slot) + 0.5),
                y: dockTop + dockHeight / 2)
    }

    func center(of location: ItemLocation) -> CGPoint {
        switch location {
        case .dock(let slot): return dockCenter(slot: slot)
        case .grid(_, let col, let row): return gridCenter(col: col, row: row)
        }
    }

    func targetLocation(for point: CGPoint, page: Int) -> ItemLocation {
        if point.y >= dockTop - 10 {
            let slot = Int((point.x - slotsX) / slotWidth)
            return .dock(slot: min(max(slot, 0), DesktopMetrics.dockSlots - 1))
        }
        let col = Int((point.x - marginX) / cellWidth)
        let row = Int((point.y - gridTop) / cellHeight)
        return .grid(page: page,
                     col: min(max(col, 0), DesktopMetrics.columns - 1),
                     row: min(max(row, 0), DesktopMetrics.rows - 1))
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

    var body: some View {
        GeometryReader { geo in
            let layout = DesktopLayout(
                width: geo.size.width,
                height: geo.size.height,
                statusHeight: max(geo.safeAreaInsets.top, 20),
                bottomInset: geo.safeAreaInsets.bottom
            )
            ZStack {
                wallpaper
                pagingGrid(layout)
                statusBar(layout)
                bottomArea(layout)
                if editing {
                    doneButton(layout)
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
        .ignoresSafeArea()
    }

    // MARK: 状态栏（仿 iOS）

    private func statusBar(_ layout: DesktopLayout) -> some View {
        VStack(spacing: 0) {
            HStack {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(Self.timeFormatter.string(from: context.date))
                        .font(.system(size: 15, weight: .semibold))
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "cellularbars")
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "wifi")
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: batterySymbol)
                        .font(.system(size: 16))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .padding(.leading, 32)
            .padding(.trailing, 26)
            .frame(height: layout.statusHeight)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private var batterySymbol: String {
        let level = UIDevice.current.batteryLevel
        let value = level < 0 ? 1 : level
        switch value {
        case ..<0.12: return "battery.0percent"
        case ..<0.37: return "battery.25percent"
        case ..<0.62: return "battery.50percent"
        case ..<0.87: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: 分页网格

    private func pagingGrid(_ layout: DesktopLayout) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(0..<store.pageCount, id: \.self) { page in
                        pageView(page, layout)
                            .frame(width: layout.width, height: layout.gridBottom)
                            .id(page)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentPage)
            .scrollDisabled(dragItemID != nil)
            Spacer()
        }
    }

    private func pageView(_ page: Int, _ layout: DesktopLayout) -> some View {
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
                    .position(layout.center(of: item.location))
            }
        }
    }

    // MARK: 底部（页点 + Dock）

    private func bottomArea(_ layout: DesktopLayout) -> some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 7) {
                ForEach(0..<store.pageCount, id: \.self) { page in
                    Circle()
                        .fill(page == (currentPage ?? 0) ? Color.white : Color.white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
            .frame(height: layout.dotsHeight)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            dock(layout)
                .padding(.bottom, layout.bottomInset + 8)
        }
    }

    private func dock(_ layout: DesktopLayout) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
                )
                .frame(width: layout.dockWidth, height: layout.dockHeight)
                .position(x: layout.width / 2, y: layout.dockTop + layout.dockHeight / 2)

            ForEach(store.items.filter { item in
                if case .dock = item.location { return true }
                return false
            }) { item in
                iconView(item, layout, showLabel: false)
                    .position(layout.center(of: item.location))
            }

            homeButton
                .position(x: layout.homeButtonCenterX, y: layout.dockTop + layout.dockHeight / 2)
        }
        .frame(width: layout.width, height: layout.height)
    }

    private var homeButton: some View {
        Button {
            goHome()
        } label: {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.14))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.9), lineWidth: 1.6)
                    .frame(width: 17, height: 17)
            }
            .frame(width: 50, height: 50)
        }
        .buttonStyle(.plain)
        .onLongPressGesture(minimumDuration: 0.4) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    // MARK: 编辑模式完成按钮

    private func doneButton(_ layout: DesktopLayout) -> some View {
        VStack {
            HStack {
                Spacer()
                Button("完成") {
                    setEditing(false)
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.5))
            }
            .padding(.trailing, 18)
            .padding(.top, layout.statusHeight + 6)
            Spacer()
        }
        .transition(.opacity)
    }

    // MARK: 图标

    private func iconView(_ item: DesktopItem, _ layout: DesktopLayout, showLabel: Bool) -> some View {
        let isDragging = dragItemID == item.id
        return DesktopIconView(item: item, size: layout.iconSize, showLabel: showLabel, editing: editing)
            .offset(isDragging ? dragOffset : .zero)
            .scaleEffect(isDragging ? 1.14 : 1)
            .shadow(color: .black.opacity(isDragging ? 0.35 : 0.18), radius: isDragging ? 12 : 4, y: isDragging ? 8 : 2)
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
                    }
                    .onEnded { value in
                        guard editing, dragItemID == item.id else { return }
                        let target = layout.targetLocation(for: value.location, page: currentPage ?? 0)
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            store.move(itemID: item.id, to: target)
                            dragItemID = nil
                            dragOffset = .zero
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
            )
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
        if editing { setEditing(false) }
        withAnimation(.easeInOut(duration: 0.3)) {
            currentPage = 0
        }
    }
}

// MARK: - 图标视图

struct DesktopIconView: View {
    let item: DesktopItem
    let size: CGFloat
    let showLabel: Bool
    let editing: Bool

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(iconGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                    )
                Image(systemName: item.symbol)
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(symbolColor)
            }
            .frame(width: size, height: size)
            if showLabel {
                Text(item.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .lineLimit(1)
            }
        }
        .rotationEffect(.degrees(editing ? 1.3 : 0))
        .animation(
            editing
                ? .easeInOut(duration: 0.13).repeatForever(autoreverses: true).delay(jiggleDelay)
                : .easeInOut(duration: 0.15),
            value: editing
        )
    }

    private var jiggleDelay: Double {
        Double(abs(item.id.hashValue % 5)) * 0.03
    }

    private var isSettings: Bool { item.id == DesktopStore.settingsID }

    private var iconGradient: LinearGradient {
        if isSettings {
            return LinearGradient(
                colors: [Color(white: 0.88), Color(white: 0.62)],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.30, green: 0.55, blue: 1.0), Color(red: 0.15, green: 0.35, blue: 0.95)],
            startPoint: .top, endPoint: .bottom
        )
    }

    private var symbolColor: Color {
        isSettings ? Color(white: 0.22) : .white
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
