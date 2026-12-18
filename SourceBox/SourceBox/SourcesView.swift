import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct SourcesView: View {
    @EnvironmentObject private var store: SourceStore
    @State private var editMode: EditMode = .inactive
    @State private var showAdd = false
    @State private var selectedSource: UUID?
    @State private var unlockRecord: SourceRecord?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    header
                    if store.records.isEmpty {
                        EmptyStateView(symbol: "books.vertical", title: "还没有软件源", message: "点左上角 + 添加一个 AltSource 源地址")
                    }
                    ForEach(store.records) { record in
                        SourceCard(record: record, editMode: editMode == .active) {
                            if editMode != .active, record.enabled {
                                selectedSource = record.id
                            }
                        }
                        .contextMenu {
                            Button {
                                Task { await store.refreshSource(record.id, force: true) }
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                            if record.isStore || (store.payloads[record.id]?.isStore ?? false) {
                                Button {
                                    unlockRecord = record
                                } label: {
                                    Label("UDID 解锁", systemImage: "lock.open")
                                }
                            }
                            Button {
                                UIPasteboard.general.string = record.urlString
                            } label: {
                                Label("复制地址", systemImage: "doc.on.doc")
                            }
                            Button(role: .destructive) {
                                store.deleteSource(record)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                    Text("点按源查看软件 · 开关可暂停使用该源 · 长按更多操作")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 110)
            }
            .sheet(item: $unlockRecord) { record in
                UnlockSheet(record: record)
            }
            .refreshable {
                await store.refreshAll(force: true)
            }
            .navigationBarHidden(true)
            .navigationDestination(item: $selectedSource) { sourceID in
                SourceAppsView(sourceID: sourceID)
            }
            .sheet(isPresented: $showAdd) {
                AddSourceSheet()
            }
            .alert("提示", isPresented: Binding(
                get: { store.globalError != nil },
                set: { if !$0 { store.globalError = nil } }
            )) {
                Button("好") { store.globalError = nil }
            } message: {
                Text(store.globalError ?? "")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 46, height: 46)
                        .glassEffect(.regular, in: Circle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button(editMode == .active ? "完成" : "Edit") {
                    withAnimation { editMode = editMode == .active ? .inactive : .active }
                }
                .font(.system(size: 16, weight: .medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: Capsule())
                .buttonStyle(.plain)
            }
            Text("SourceBox")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(red: 0.0, green: 0.48, blue: 0.52))
                .padding(.top, 10)
            Text("软件源")
                .font(.system(size: 38, weight: .bold))
        }
        .padding(.top, 6)
    }
}

struct SourceCard: View {
    @EnvironmentObject private var store: SourceStore
    var record: SourceRecord
    var editMode: Bool
    var onTap: () -> Void

    private var refreshStatusText: String {
        if let progress = store.refreshProgress[record.id] {
            return "缓存数据 · 刷新中 \(Int(progress * 100))%"
        }
        return "缓存数据 · 刷新中…"
    }

    var body: some View {
        let source = store.payloads[record.id]
        let tint = source?.tintColor != nil ? Color(hex: source?.tintColor) : Color.fallbackTint(for: record.urlString)
        HStack(spacing: 14) {
            if editMode {
                Button {
                    store.deleteSource(record)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.red)
                        .background(Circle().fill(.white))
                }
                .buttonStyle(.plain)
            }
            // Tappable area: icon + texts (the toggle on the right keeps its
            // own touches).
            Button(action: onTap) {
                HStack(spacing: 14) {
                    SourceIconView(iconURL: source?.iconURL, name: source?.name ?? store.sourceName(for: record), size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source?.name ?? store.sourceName(for: record))
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if store.refreshing.contains(record.id), source != nil {
                            // Cache-first: keep showing data while refreshing.
                            Text(refreshStatusText)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        } else if let error = record.lastError {
                            Text(source != nil ? "缓存数据 · 刷新失败（\(error)）" : error)
                                .font(.system(size: 13))
                                .foregroundStyle(.yellow)
                                .lineLimit(1)
                        } else if let source, source.isStore, source.lockedCount > 0 {
                            Text("\(source.lockedCount) 个软件需解锁 · \(SourceBoxDate.relative(record.lastFetchedAt))")
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        } else {
                            Text(SourceBoxDate.relative(record.lastFetchedAt))
                                .font(.system(size: 14))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Right column: app count on top, enable toggle below it.
            VStack(spacing: 6) {
                if store.refreshing.contains(record.id) {
                    ProgressView()
                        .tint(.white)
                        .frame(height: 30)
                } else if let source {
                    Text("\(source.apps.count)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 34)
                        .frame(height: 30)
                        .padding(.horizontal, 4)
                        .background(Color.white.opacity(0.28), in: Capsule())
                } else {
                    Color.clear.frame(height: 30)
                }
                Toggle("", isOn: Binding(
                    get: { record.enabled },
                    set: { store.setEnabled(record, $0) }
                ))
                .labelsHidden()
                .tint(.green)
                .scaleEffect(0.78)
                .frame(height: 26)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 96)
        .background(tint.opacity(record.enabled ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .saturation(record.enabled ? 1 : 0.35)
    }
}

struct AddSourceSheet: View {
    @EnvironmentObject private var store: SourceStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var showScanner = false
    @State private var showImporter = false

    var body: some View {
        NavigationStack {
            Form {
                Section("源地址") {
                    TextField("https://…/apps.json", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            urlText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                    }
                    if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                        Button {
                            showScanner = true
                        } label: {
                            Label("扫码添加", systemImage: "qrcode.viewfinder")
                        }
                    }
                    Button {
                        showImporter = true
                    } label: {
                        Label("从文件导入 JSON", systemImage: "folder")
                    }
                }
                Section {
                    Button("添加") {
                        store.addSource(urlString: urlText)
                        if store.globalError == nil { dismiss() }
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("添加软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerView { value in
                    urlText = value
                    showScanner = false
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        store.addLocalSource(data: data, suggestedName: url.lastPathComponent)
                        if store.globalError == nil { dismiss() }
                    } else {
                        store.globalError = "读取文件失败"
                    }
                case .failure(let error):
                    store.globalError = error.localizedDescription
                }
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onScan: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onScan: (String) -> Void
        private var delivered = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    delivered = true
                    dataScanner.stopScanning()
                    onScan(value)
                    return
                }
            }
        }
    }
}

struct SourceAppsView: View {
    @EnvironmentObject private var store: SourceStore
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue
    @AppStorage("sourcebox.sortMode") private var sortRaw: String = CatalogSort.defaultOrder.rawValue
    var sourceID: UUID
    @State private var revealLimit = 240
    @State private var showUnlock = false

    private var layout: CatalogLayout { CatalogLayout(rawValue: layoutRaw) ?? .banner }
    private var sort: CatalogSort { CatalogSort(rawValue: sortRaw) ?? .defaultOrder }

    /// Merges same-app duplicates inside one source (e.g. two versions of
    /// one store app) into a single row with the rest as alternates.
    private static func grouped(_ entries: [CatalogApp]) -> [CatalogApp] {
        var groups: [String: [CatalogApp]] = [:]
        var order: [String] = []
        for entry in entries {
            let key = entry.app.isStoreApp
                ? "name:" + CatalogApp.normalizedName(entry.app.name) + "|" + CatalogApp.majorVersion(entry.latest?.version)
                : "bid:" + entry.app.bundleIdentifier
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        return order.map { key in
            let members = groups[key] ?? []
            var primary = members.max { a, b in
                let sa = CatalogApp.entryScore(a), sb = CatalogApp.entryScore(b)
                if sa.0 != sb.0 { return sa.0 < sb.0 }
                if sa.1 != sb.1 { return sa.1 < sb.1 }
                return VersionCompare.compare(sa.2, sb.2) == .orderedAscending
            } ?? members[0]
            primary.groupKey = key
            primary.alternates = members.filter { $0.id != primary.id }
            return primary
        }
    }

    var body: some View {
        let source = store.payloads[sourceID]
        let record = store.records.first { $0.id == sourceID }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let source {
                    if source.isStore, source.lockedCount > 0 {
                        HStack(spacing: 10) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(source.lockedCount) 个软件待解锁")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("绑定 UDID 解锁后即可下载")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("去解锁") { showUnlock = true }
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                                .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    if let description = source.description, !description.isEmpty {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    let entries = sort.sorted(Self.grouped(
                        source.apps
                            .filter { $0.latest != nil }
                            .map { CatalogApp(app: $0, sourceID: sourceID, sourceName: source.name, sourceTint: source.tintColor) }
                    ))
                    if layout == .banner {
                        ForEach(entries.prefix(revealLimit)) { entry in
                            CatalogRow(entry: entry)
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(entries.prefix(revealLimit)) { entry in
                                CatalogGridCell(entry: entry)
                            }
                        }
                    }
                    if entries.count > revealLimit {
                        Color.clear.frame(height: 1)
                            .onAppear { revealLimit += 240 }
                    }
                } else {
                    EmptyStateView(symbol: "exclamationmark.triangle", title: "源数据不可用", message: record?.lastError ?? "请下拉刷新重试")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 110)
        }
        .navigationTitle(source?.name ?? "软件源")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    SortToggleButton()
                    LayoutToggleButton()
                }
            }
        }
        .refreshable {
            await store.refreshSource(sourceID, force: true)
        }
        .sheet(isPresented: $showUnlock) {
            if let record {
                UnlockSheet(record: record)
            }
        }
    }
}
