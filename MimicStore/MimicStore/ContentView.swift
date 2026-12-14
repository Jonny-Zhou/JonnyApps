import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: MimicStoreStore

    var body: some View {
        TabView {
            AppListView()
                .tabItem { Label("应用", systemImage: "square.grid.2x2") }
            SourcesView()
                .tabItem { Label("源管理", systemImage: "books.vertical") }
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .overlay(alignment: .bottom) {
            if let message = store.busyMessage {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(message).font(.subheadline)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 60)
            }
        }
    }
}

// MARK: - 应用列表（TrollStore 式面板）

struct AppListView: View {
    @EnvironmentObject var store: MimicStoreStore
    @State private var showImporter = false
    @State private var errorText: String?
    @State private var selectedApp: MimicApp?

    var body: some View {
        NavigationStack {
            Group {
                if store.apps.isEmpty {
                    ContentUnavailableView {
                        Label("还没有安装应用", systemImage: "app.dashed")
                    } description: {
                        Text("从源管理下载，或导入本地 IPA，应用会出现在这里。")
                    } actions: {
                        Button("导入 IPA") { showImporter = true }
                    }
                } else {
                    List {
                        Section {
                            ForEach(store.apps) { app in
                                Button { selectedApp = app } label: { AppRow(app: app) }
                                    .buttonStyle(.plain)
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            store.uninstall(app: app)
                                        } label: { Label("卸载", systemImage: "trash") }
                                    }
                            }
                        } header: {
                            Text("已安装 \(store.apps.count) 个应用")
                        }
                    }
                }
            }
            .navigationTitle("MimicStore")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .sheet(item: $selectedApp) { app in
                AppDetailView(app: app)
            }
            .alert("出错了", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorText ?? "") }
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
}

struct AppRow: View {
    @EnvironmentObject var store: MimicStoreStore
    let app: MimicApp

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let icon = store.iconImage(for: app) {
                    Image(uiImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "app.fill").resizable().scaledToFit()
                        .foregroundStyle(.secondary).padding(10)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline)
                Text("\(app.version) · \(app.bundleIdentifier)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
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

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Group {
                            if let icon = store.iconImage(for: app) {
                                Image(uiImage: icon).resizable().scaledToFit()
                            } else {
                                Image(systemName: "app.fill").resizable().scaledToFit()
                                    .foregroundStyle(.secondary).padding(12)
                            }
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.title3.bold())
                            Text("版本 \(app.version)\(app.buildVersion.isEmpty ? "" : " (\(app.buildVersion))")")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("操作") {
                    Button {
                        Task { await runEngineAction { try await store.engine.launch(app: app) } }
                    } label: { Label("打开", systemImage: "play.fill") }
                    Button {
                        Task { await runEngineAction { try await store.engine.terminate(app: app) } }
                    } label: { Label("关闭", systemImage: "stop.fill") }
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
                    store.uninstall(app: app)
                    dismiss()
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

    private func runEngineAction(_ action: () async throws -> Void) async {
        do { try await action() } catch { notice = error.localizedDescription }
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
