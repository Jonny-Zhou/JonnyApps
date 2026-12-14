import SwiftUI

// MARK: - 源管理

struct SourcesView: View {
    @EnvironmentObject var store: MimicStoreStore
    @State private var newSourceURL = ""
    @State private var showAdd = false
    @State private var selectedSource: SubscribedSource?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.sources) { source in
                        Button { selectedSource = source } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.name.isEmpty ? "未命名源" : source.name).font(.headline)
                                Text(source.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        offsets.map { store.sources[$0] }.forEach { store.removeSource($0) }
                    }
                } header: {
                    Text("已订阅 \(store.sources.count) 个源")
                } footer: {
                    Text("支持 AltStore 格式软件源。从源安装的应用会进入「应用」列表。")
                }
            }
            .navigationTitle("源管理")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .alert("添加源", isPresented: $showAdd) {
                TextField("源地址（apps.json 的 URL）", text: $newSourceURL)
                    .keyboardType(.URL).autocorrectionDisabled()
                Button("添加") {
                    store.addSource(urlString: newSourceURL)
                    newSourceURL = ""
                }
                Button("取消", role: .cancel) { newSourceURL = "" }
            }
            .sheet(item: $selectedSource) { source in
                SourceAppsView(source: source)
            }
        }
    }
}

struct SourceAppsView: View {
    @EnvironmentObject var store: MimicStoreStore
    @Environment(\.dismiss) var dismiss
    let source: SubscribedSource

    @State private var fetched: AltSource?
    @State private var errorText: String?
    @State private var installingID: String?
    @State private var searchText = ""

    var filteredApps: [AltSourceApp] {
        guard let apps = fetched?.apps else { return [] }
        if searchText.isEmpty { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let errorText {
                    ContentUnavailableView("源加载失败", systemImage: "exclamationmark.triangle",
                                           description: Text(errorText))
                } else if fetched == nil {
                    ProgressView("正在加载源…")
                } else if filteredApps.isEmpty {
                    ContentUnavailableView("没有应用", systemImage: "magnifyingglass")
                } else {
                    List(filteredApps) { app in
                        HStack(spacing: 12) {
                            AsyncImage(url: app.iconURL.flatMap { URL(string: $0) }) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                Image(systemName: "app.fill").foregroundStyle(.secondary)
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 11))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).font(.headline)
                                Text(app.subtitle ?? app.latestVersion?.version ?? "")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if installingID == app.id {
                                ProgressView()
                            } else if store.apps.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) {
                                Text("已安装").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button("获取") { Task { await install(app) } }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                            }
                        }
                    }
                    .searchable(text: $searchText, prompt: "搜索应用")
                }
            }
            .navigationTitle(fetched?.name ?? source.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            fetched = try await store.fetchSource(source)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func install(_ app: AltSourceApp) async {
        installingID = app.id
        defer { installingID = nil }
        do {
            _ = try await store.downloadAndInstall(sourceApp: app, sourceName: fetched?.name ?? source.name)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject var store: MimicStoreStore

    var body: some View {
        NavigationStack {
            List {
                Section("关于") {
                    LabeledContent("版本", value: "0.1.0（原型）")
                    LabeledContent("已安装应用", value: "\(store.apps.count) 个")
                    LabeledContent("订阅源", value: "\(store.sources.count) 个")
                }
                Section("当前阶段") {
                    Text("原型期：安装面板、IPA 导入、源下载、数据文件夹与桌面图标意图已就绪。客体运行时（打开/关闭应用、模块注入）是下一阶段，接入后应用即可真正运行。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section("数据位置") {
                    Text("应用包与数据在「文件」App 的 MimicStore/Apps 文件夹下，可直接查看与备份。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
        }
    }
}
