import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: MimicStoreStore
    @State private var selectedTab = 0
    @State private var showContainerToast = HostEnvironment.isGuestHosted

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                AppListView()
                    .tabItem { Label("应用", systemImage: "square.grid.2x2") }
                    .tag(0)
                SourcesView()
                    .tabItem { Label("源", systemImage: "books.vertical") }
                    .tag(1)
                ModulesView()
                    .tabItem { Label("模块", systemImage: "puzzlepiece.extension") }
                    .tag(2)
                SettingsView()
                    .tabItem { Label("配置", systemImage: "gearshape") }
                    .tag(3)
            }

            if let guestID = store.activeGuestID {
                GuestOverlayView(appID: guestID)
                    .transition(.opacity.combined(with: .offset(y: 24)))
                    .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.activeGuestID)
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if showContainerToast && selectedTab == 0 && store.activeGuestID == nil {
                    Label(HostEnvironment.guestHostedNotice, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                        .padding(.horizontal, 16)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if let message = store.busyMessage {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(message).font(.subheadline)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .allowsHitTesting(false)
                }
            }
            .padding(.bottom, 60)
            .animation(.easeInOut(duration: 0.3), value: showContainerToast)
            .animation(.easeInOut(duration: 0.25), value: store.busyMessage)
        }
        .task {
            guard showContainerToast else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                showContainerToast = false
            }
        }
    }
}

// MARK: - 客体全屏层

struct GuestOverlayView: View {
    @EnvironmentObject var store: MimicStoreStore
    let appID: UUID

    @State private var errorText: String?

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if let host = store.engine.hostViewController(for: appID) {
                    GuestHostView(controller: host)
                        .id(appID)
                        .ignoresSafeArea()
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在启动…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                    .ignoresSafeArea()
                }
            }

            HStack {
                Button {
                    store.hideGuest()
                } label: {
                    Label("返回", systemImage: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    terminateActiveGuest()
                } label: {
                    Label("关闭应用", systemImage: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .alert("出错了", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    private func terminateActiveGuest() {
        guard let app = store.apps.first(where: { $0.id == appID }) else { return }
        Task {
            do {
                try await store.terminateApp(app)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

struct GuestHostView: UIViewControllerRepresentable {
    let controller: UIViewController

    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

// MARK: - 应用列表（TrollStore 式面板）

struct AppListView: View {
    @EnvironmentObject var store: MimicStoreStore

    @AppStorage("mimicDisplayMode") private var displayMode: Int = 1
    @AppStorage("mimicLastListMode") private var lastListMode: Int = 1
    @AppStorage("mimicLastGridMode") private var lastGridMode: Int = 3

    @State private var showImporter = false
    @State private var showInstallMenu = false
    @State private var showLinkAlert = false
    @State private var showSideStoreToast = false
    @State private var linkText = ""
    @State private var errorText: String?
    @State private var selectedApp: MimicApp?
    @State private var homeGuideApp: MimicApp?
    @State private var pendingUninstall: MimicApp?

    private var isGridMode: Bool { displayMode >= 3 }

    var body: some View {
        NavigationStack {
            Group {
                if store.apps.isEmpty {
                    emptyState
                } else if isGridMode {
                    gridContent
                } else {
                    listContent
                }
            }
            .animation(.easeInOut(duration: 0.25), value: displayMode)
            .navigationTitle("MimicStore")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 0) {
                        plusButton
                        SideStorePlaceholderButton { showSideStoreToast = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 0) {
                        linkButton
                        DisplayModeButton(mode: $displayMode,
                                          lastListMode: $lastListMode,
                                          lastGridMode: $lastGridMode)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if showSideStoreToast {
                    SideStoreToast()
                        .padding(.bottom, 60)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: showSideStoreToast)
            .task(id: showSideStoreToast) {
                guard showSideStoreToast else { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                showSideStoreToast = false
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .sheet(item: $selectedApp) { app in
                AppDetailView(app: app)
            }
            .sheet(item: $homeGuideApp) { app in
                HomeIconGuideView(app: app)
            }
            .confirmationDialog("卸载 \(pendingUninstall?.name ?? "")？应用包与数据文件夹都会删除。",
                                isPresented: Binding(get: { pendingUninstall != nil },
                                                     set: { if !$0 { pendingUninstall = nil } }),
                                titleVisibility: .visible) {
                Button("卸载", role: .destructive) {
                    if let app = pendingUninstall { uninstall(app) }
                    pendingUninstall = nil
                }
                Button("取消", role: .cancel) { pendingUninstall = nil }
            }
            .alert("通过链接安装", isPresented: $showLinkAlert) {
                TextField("IPA 下载链接", text: $linkText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("安装") { installFromLink() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("粘贴 IPA 的直链，下载完成后自动安装。")
            }
            .alert("出错了", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .onAppear { normalizeModes() }
        }
    }

    // MARK: 空状态

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有安装应用", systemImage: "app.dashed")
        } description: {
            Text("从源下载，或导入本地 IPA，应用会出现在这里。")
        } actions: {
            Button("导入 IPA") { showImporter = true }
            Button("从链接安装") { showLinkAlert = true }
        }
    }

    // MARK: 工具栏按钮（点按 / 长按分流）

    private var linkButton: some View {
        Button { showLinkAlert = true } label: {
            Image(systemName: "link")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 54, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("链接安装")
    }

    private var plusButton: some View {
        Image(systemName: "plus")
            .font(.system(size: 19, weight: .semibold))
            .frame(width: 54, height: 44)
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.45)
                    .exclusively(before: TapGesture())
                    .onEnded { value in
                        switch value {
                        case .first:
                            haptic()
                            showImporter = true
                        case .second:
                            showInstallMenu = true
                        }
                    }
            )
            .accessibilityLabel("安装应用")
            .accessibilityHint("点按选择安装方式，长按直接导入 IPA")
            .accessibilityAction(named: "直接导入 IPA") { showImporter = true }
            // 二级菜单：贴着 + 号展开，不再单独弹大卡片。
            .popover(isPresented: $showInstallMenu, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    installMenuRow(icon: "doc.badge.plus", title: "通过 IPA 文件安装") {
                        showInstallMenu = false
                        presentAfterMenuDismiss { showImporter = true }
                    }
                    Divider().padding(.leading, 46)
                    installMenuRow(icon: "link.badge.plus", title: "通过链接安装") {
                        showInstallMenu = false
                        presentAfterMenuDismiss { showLinkAlert = true }
                    }
                }
                .frame(width: 252)
                .presentationCompactAdaptation(.popover)
            }
    }

    private func installMenuRow(icon: String, title: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                    .frame(width: 22)
                Text(title).font(.subheadline)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 等菜单收起动画结束再呈现下一个界面，避免呈现冲突。
    private func presentAfterMenuDismiss(_ present: @escaping () -> Void) {
        Task {
            try? await Task.sleep(nanoseconds: 280_000_000)
            present()
        }
    }

    // MARK: 列表布局（模式 1 = 列表 · 1 列，模式 2 = 列表 · 2 列卡片）

    private var listContent: some View {
        Group {
            if displayMode == 2 {
                twoColumnContent
            } else {
                oneColumnContent
            }
        }
    }

    private var oneColumnContent: some View {
        List {
            Section {
                ForEach(store.apps) { app in
                    Button { openApp(app) } label: {
                        AppRow(app: app,
                               isRunning: store.runningIDs.contains(app.id))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { appContextMenu(for: app) }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            pendingUninstall = app
                        } label: { Label("卸载", systemImage: "trash") }
                    }
                }
            } header: {
                Text("已安装 \(store.apps.count) 个应用")
            }
        }
    }

    private var twoColumnContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("已安装 \(store.apps.count) 个应用")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12)],
                          spacing: 12) {
                    ForEach(store.apps) { app in
                        Button { openApp(app) } label: {
                            AppCardView(app: app,
                                        isRunning: store.runningIDs.contains(app.id))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { appContextMenu(for: app) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    // MARK: 网格布局（模式 3 / 4 / 5）

    private var gridContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("已安装 \(store.apps.count) 个应用")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16),
                                         count: min(max(displayMode, 3), 5)),
                          spacing: 20) {
                    ForEach(store.apps) { app in
                        Button { openApp(app) } label: {
                            AppGridCell(app: app,
                                        isRunning: store.runningIDs.contains(app.id))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { appContextMenu(for: app) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    // MARK: 长按菜单

    @ViewBuilder
    private func appContextMenu(for app: MimicApp) -> some View {
        Group {
            Button { openApp(app) } label: { Label("打开", systemImage: "play.fill") }
            if store.runningIDs.contains(app.id) {
                Button { closeApp(app) } label: { Label("关闭", systemImage: "stop.fill") }
            }
            Button { openDataFolder(app) } label: { Label("数据文件夹", systemImage: "folder") }
            Button { homeGuideApp = app } label: { Label("创建到桌面", systemImage: "house") }
            Button { selectedApp = app } label: { Label("应用信息", systemImage: "info.circle") }
            Divider()
            Button(role: .destructive) { pendingUninstall = app } label: {
                Label("卸载", systemImage: "trash")
            }
        }
        .tint(.primary)
    }

    // MARK: 显示模式

    private func normalizeModes() {
        if !(1...5).contains(displayMode) { displayMode = 1 }
        if !(1...2).contains(lastListMode) { lastListMode = 1 }
        if !(3...5).contains(lastGridMode) { lastGridMode = 3 }
    }

    // MARK: 应用操作

    private func openApp(_ app: MimicApp) {
        if store.runningIDs.contains(app.id) {
            store.showGuest(app)
        } else {
            Task {
                do {
                    try await store.launchApp(app)
                } catch {
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func closeApp(_ app: MimicApp) {
        Task {
            do {
                try await store.terminateApp(app)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func uninstall(_ app: MimicApp) {
        if store.runningIDs.contains(app.id) {
            Task {
                try? await store.terminateApp(app)
                store.uninstall(app: app)
            }
        } else {
            store.uninstall(app: app)
        }
    }

    private func openDataFolder(_ app: MimicApp) {
        let folder = store.dataFolderURL(for: app)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 经「文件」App 打开 MimicStore 的 Documents/Apps/<uuid>/Data
        if let url = URL(string: "shareddocuments://\(folder.path)") {
            UIApplication.shared.open(url) { ok in
                if !ok {
                    errorText = "没能直接打开「文件」。路径：MimicStore/Apps/\(app.id.uuidString)/Data，可在「文件」App 的 MimicStore 文件夹里找到。"
                }
            }
        }
    }

    // MARK: 安装

    private func installFromLink() {
        let trimmed = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorText = "链接是空的，先粘贴 IPA 的下载链接。"
            return
        }
        Task {
            do {
                let installed = try await store.installFromLink(urlString: trimmed)
                linkText = ""
                selectedApp = installed
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let local = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.removeItem(at: local)
                    try FileManager.default.copyItem(at: url, to: local)
                    let installed = try await store.installIPA(at: local, sourceName: nil)
                    selectedApp = installed
                } catch {
                    errorText = error.localizedDescription
                }
            }
        case .failure(let error):
            errorText = error.localizedDescription
        }
    }

    private func haptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

// MARK: - 图标 / 行 / 格

struct AppIconView: View {
    @EnvironmentObject var store: MimicStoreStore
    let app: MimicApp
    let size: CGFloat
    var cornerRadius: CGFloat? = nil

    var body: some View {
        Group {
            if let icon = store.iconImage(for: app) {
                Image(uiImage: icon).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "app.fill")
                        .font(.system(size: size * 0.45))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.22))
    }
}

struct AppRow: View {
    let app: MimicApp
    var isRunning: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(app: app, size: 52, cornerRadius: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                Text("\(app.version) · \(app.bundleIdentifier)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if isRunning {
                    HStack(spacing: 5) {
                        Circle().fill(.green).frame(width: 7, height: 7)
                        Text("运行中").font(.caption).foregroundStyle(.green)
                    }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

/// 列表 · 2 列的卡片（参考 LC 两列卡片）：图标+版本、名称、运行状态、打开胶囊。
struct AppCardView: View {
    let app: MimicApp
    var isRunning: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    AppIconView(app: app, size: 52, cornerRadius: 12)
                    Text(app.version)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(app.bundleIdentifier)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isRunning {
                        HStack(spacing: 4) {
                            Circle().fill(.green).frame(width: 6, height: 6)
                            Text("运行中").font(.caption2).foregroundStyle(.green)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            HStack {
                Spacer()
                Text("打开")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(Color.accentColor, in: Capsule())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .background(Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct AppGridCell: View {
    let app: MimicApp
    var isRunning: Bool = false

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                iconWithBadge(size: geo.size.width * 0.72)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .aspectRatio(1, contentMode: .fit)

            Text(app.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 30, alignment: .top)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func iconWithBadge(size: CGFloat) -> some View {
        AppIconView(app: app, size: size)
            .overlay(alignment: .topTrailing) {
                if isRunning {
                    Circle()
                        .fill(.green)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                        .offset(x: 4, y: -4)
                }
            }
    }
}

// MARK: - 应用详情 / 操作

struct AppDetailView: View {
    @EnvironmentObject var store: MimicStoreStore
    @Environment(\.dismiss) var dismiss
    let app: MimicApp

    @State private var notice: String?
    @State private var confirmUninstall = false
    @State private var showHomeIconGuide = false

    private var isRunning: Bool { store.runningIDs.contains(app.id) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AppIconView(app: app, size: 64, cornerRadius: 14)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.title3.bold())
                            Text("版本 \(app.version)\(app.buildVersion.isEmpty ? "" : " (\(app.buildVersion))")")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                            if isRunning {
                                HStack(spacing: 5) {
                                    Circle().fill(.green).frame(width: 7, height: 7)
                                    Text("运行中").font(.caption.weight(.semibold)).foregroundStyle(.green)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.green.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }

                Section("操作") {
                    Button {
                        openApp()
                    } label: { Label("打开", systemImage: "play.fill") }
                    if isRunning {
                        Button {
                            closeApp()
                        } label: { Label("关闭", systemImage: "stop.fill") }
                    }
                    Button {
                        openDataFolder()
                    } label: { Label("打开数据文件夹", systemImage: "folder") }
                    Button {
                        showHomeIconGuide = true
                    } label: { Label("创建到桌面", systemImage: "house") }
                }

                Section("信息") {
                    LabeledContent("最低系统", value: app.minimumOSVersion.isEmpty ? "—" : "iOS \(app.minimumOSVersion)")
                    LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                    LabeledContent("安装时间", value: app.installedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("来源", value: app.sourceName ?? "本地导入")
                }

                Section {
                    Button(role: .destructive) { confirmUninstall = true } label: {
                        Label("卸载", systemImage: "trash")
                    }
                }
            }
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("卸载 \(app.name)？应用包与数据文件夹都会删除。",
                                isPresented: $confirmUninstall, titleVisibility: .visible) {
                Button("卸载", role: .destructive) {
                    uninstall()
                }
                Button("取消", role: .cancel) {}
            }
            .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(notice ?? "") }
            .sheet(isPresented: $showHomeIconGuide) {
                HomeIconGuideView(app: app)
            }
        }
    }

    private func openApp() {
        if isRunning {
            store.showGuest(app)
            dismiss()
            return
        }
        Task {
            do {
                try await store.launchApp(app)
                dismiss()
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func closeApp() {
        Task {
            do {
                try await store.terminateApp(app)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func uninstall() {
        if isRunning {
            Task {
                try? await store.terminateApp(app)
                store.uninstall(app: app)
                dismiss()
            }
        } else {
            store.uninstall(app: app)
            dismiss()
        }
    }

    private func openDataFolder() {
        let folder = store.dataFolderURL(for: app)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 经「文件」App 打开 MimicStore 的 Documents/Apps/<uuid>/Data
        if let url = URL(string: "shareddocuments://\(folder.path)") {
            UIApplication.shared.open(url) { ok in
                if !ok {
                    notice = "没能直接打开「文件」。路径：MimicStore/Apps/\(app.id.uuidString)/Data，可在「文件」App 的 MimicStore 文件夹里找到。"
                }
            }
        }
    }
}

struct HomeIconGuideView: View {
    @Environment(\.dismiss) var dismiss
    let app: MimicApp

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("iOS 不允许应用直接往桌面放图标，需要经「快捷指令」添加一次。添加后桌面会出现「\(app.name)」的图标，点开直达这个应用。")
                }
                Section("步骤") {
                    Label("打开「快捷指令」App，新建快捷指令", systemImage: "1.circle")
                    Label("添加操作：搜索 MimicStore，选「打开应用」", systemImage: "2.circle")
                    Label("应用选「\(app.name)」", systemImage: "3.circle")
                    Label("点分享 → 添加到主屏幕，图标和名称可改", systemImage: "4.circle")
                }
                Section {
                    Button("打开快捷指令") {
                        if let url = URL(string: "shortcuts://") {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }
            .navigationTitle("创建到桌面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
        }
    }
}

// MARK: - 显示模式（应用页 / 源页共用）

/// 五档：列表 · 1 列 / 列表 · 2 列 / 网格 · 3 列 / 网格 · 4 列 / 网格 · 5 列。
enum MimicDisplayMode {
    static func title(_ mode: Int) -> String {
        switch mode {
        case 1: return "列表 · 1 列"
        case 2: return "列表 · 2 列"
        case 3: return "网格 · 3 列"
        case 4: return "网格 · 4 列"
        default: return "网格 · 5 列"
        }
    }

    static func icon(_ mode: Int) -> String {
        mode <= 2 ? "list.bullet" : "square.grid.2x2"
    }
}

/// 显示模式按钮：点按在列表/网格间切换，长按出五档菜单。点按区 54×44。
struct DisplayModeButton: View {
    @Binding var mode: Int
    @Binding var lastListMode: Int
    @Binding var lastGridMode: Int

    @State private var showMenu = false

    private var isGridMode: Bool { mode >= 3 }

    var body: some View {
        Image(systemName: isGridMode ? "square.grid.3x3" : "list.bullet")
            .font(.system(size: 19, weight: .semibold))
            .frame(width: 54, height: 44)
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.45)
                    .exclusively(before: TapGesture())
                    .onEnded { value in
                        switch value {
                        case .first:
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            showMenu = true
                        case .second:
                            mode = isGridMode ? lastListMode : lastGridMode
                        }
                    }
            )
            .accessibilityLabel("显示方式")
            .accessibilityHint("点按在列表和网格间切换，长按选择档位")
            .accessibilityAction(named: "选择显示档位") { showMenu = true }
            .confirmationDialog("显示方式", isPresented: $showMenu, titleVisibility: .visible) {
                ForEach(1...5, id: \.self) { option in
                    Button {
                        setMode(option)
                    } label: {
                        Label(MimicDisplayMode.title(option),
                              systemImage: option == mode ? "checkmark" : MimicDisplayMode.icon(option))
                    }
                }
                Button("取消", role: .cancel) {}
            }
    }

    private func setMode(_ newMode: Int) {
        mode = newMode
        if newMode <= 2 { lastListMode = newMode } else { lastGridMode = newMode }
    }
}

// MARK: - SideStore 预留入口

/// 左胶囊的 SideStore 预留位：图标先行，点按只弹「敬请期待」，不跳转。
struct SideStorePlaceholderButton: View {
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Image(systemName: "storefront")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 54, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("SideStore（敬请期待）")
    }
}

struct SideStoreToast: View {
    var body: some View {
        Label("SideStore 入口敬请期待", systemImage: "storefront")
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .allowsHitTesting(false)
    }
}
