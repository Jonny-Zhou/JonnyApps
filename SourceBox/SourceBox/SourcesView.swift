import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct SourcesView: View {
    @EnvironmentObject private var store: SourceStore
    @State private var editMode: EditMode = .inactive
    @State private var showAdd = false
    @State private var selectedSource: UUID?
    @State private var unlockRecord: SourceRecord?
    /// Working order while editing; committed on 完成 (exit saves).
    @State private var draftOrder: [UUID] = []
    @State private var draggingID: UUID?
    @State private var dragTranslation: CGFloat = 0
    @State private var dragStartIndex = 0

    /// Card height (96) + stack spacing (14): one reorder step.
    private let rowStep: CGFloat = 110

    private var displayedRecords: [SourceRecord] {
        guard editMode == .active, !draftOrder.isEmpty else { return store.records }
        let byID = Dictionary(uniqueKeysWithValues: store.records.map { ($0.id, $0) })
        var ordered = draftOrder.compactMap { byID[$0] }
        let placed = Set(ordered.map { $0.id })
        ordered += store.records.filter { !placed.contains($0.id) }
        return ordered
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    header
                    if store.records.isEmpty {
                        EmptyStateView(symbol: "books.vertical", title: "还没有软件源", message: "点左上角 + 添加一个 AltSource 源地址")
                    }
                    ForEach(displayedRecords) { record in
                        SourceCard(
                            record: record,
                            editMode: editMode == .active,
                            onDrag: { value in dragChanged(record, value) },
                            onDragEnd: { dragEnded() }
                        ) {
                            if editMode != .active, record.enabled {
                                selectedSource = record.id
                            }
                        }
                        .offset(y: dragOffset(for: record))
                        .scaleEffect(draggingID == record.id ? 1.02 : 1)
                        .shadow(color: .black.opacity(draggingID == record.id ? 0.25 : 0), radius: 12, y: 6)
                        .zIndex(draggingID == record.id ? 1 : 0)
                        .contextMenu {
                            if editMode != .active {
                                Button {
                                    Task { await store.refreshSource(record.id, force: true) }
                                } label: {
                                    Label("刷新", systemImage: "arrow.clockwise")
                                }
                                if store.isStoreSource(record) {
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
                    }
                    Text(editMode == .active
                         ? "拖动右侧手柄调整顺序 · 点「完成」保存"
                         : "点按源查看软件 · 开关可暂停使用该源 · 长按更多操作")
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
                Button(editMode == .active ? "完成" : "编辑") {
                    toggleEditMode()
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

    // MARK: Drag reorder (edit mode)

    private func toggleEditMode() {
        withAnimation(.snappy(duration: 0.25)) {
            if editMode == .active {
                // Exit saves the order.
                store.applySourceOrder(draftOrder)
                draftOrder = []
                draggingID = nil
                dragTranslation = 0
                editMode = .inactive
            } else {
                draftOrder = store.records.map { $0.id }
                editMode = .active
            }
        }
    }

    private func dragChanged(_ record: SourceRecord, _ value: DragGesture.Value) {
        if draggingID == nil {
            draggingID = record.id
            dragStartIndex = draftOrder.firstIndex(of: record.id) ?? 0
        }
        guard draggingID == record.id else { return }
        dragTranslation = value.translation.height
        guard let current = draftOrder.firstIndex(of: record.id) else { return }
        let target = min(max(dragStartIndex + Int((dragTranslation / rowStep).rounded()), 0), draftOrder.count - 1)
        if target != current {
            withAnimation(.snappy(duration: 0.2)) {
                draftOrder.move(fromOffsets: IndexSet(integer: current), toOffset: target > current ? target + 1 : target)
            }
        }
    }

    private func dragEnded() {
        withAnimation(.snappy(duration: 0.2)) {
            draggingID = nil
            dragTranslation = 0
        }
    }

    /// The dragged card sticks to the finger: its layout slot already
    /// moved by whole rows, so the offset only carries the remainder.
    private func dragOffset(for record: SourceRecord) -> CGFloat {
        guard draggingID == record.id,
              let current = draftOrder.firstIndex(of: record.id) else { return 0 }
        return dragTranslation - CGFloat(current - dragStartIndex) * rowStep
    }
}

struct SourceCard: View {
    @EnvironmentObject private var store: SourceStore
    var record: SourceRecord
    var editMode: Bool
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    var onTap: () -> Void

    private var refreshStatusText: String {
        if let progress = store.refreshProgress[record.id] {
            return "缓存数据 · 刷新中 \(Int(progress * 100))%"
        }
        return "缓存数据 · 刷新中…"
    }

    /// " · 已过滤 N 个" when this source carries hidden junk entries.
    private var filteredSuffix: String {
        let count = store.filteredCount(for: record)
        return count > 0 ? " · 已过滤 \(count) 个" : ""
    }

    var body: some View {
        let source = store.payloads[record.id]
        // Metadata fallbacks keep name/icon/tint/count correct before the
        // payload finishes loading (or if its cache is damaged).
        let tintHex = store.sourceTint(for: record)
        let tint = tintHex != nil ? Color(hex: tintHex) : Color.fallbackTint(for: record.urlString)
        let hasData = source != nil || store.metadata[record.id] != nil
        let appCount = store.appCount(for: record)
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
                    SourceIconView(iconURL: store.sourceIconURL(for: record), name: store.sourceName(for: record), size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.sourceName(for: record))
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if store.refreshing.contains(record.id), hasData {
                            // Cache-first: keep showing data while refreshing.
                            Text(refreshStatusText)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        } else if let error = record.lastError {
                            Text(hasData ? "缓存数据 · 刷新失败（\(error)）" : error)
                                .font(.system(size: 13))
                                .foregroundStyle(.yellow)
                                .lineLimit(1)
                        } else if store.isStoreSource(record), store.lockedCount(for: record) > 0 {
                            Text("\(store.lockedCount(for: record)) 个软件需解锁 · \(SourceBoxDate.relative(record.lastFetchedAt))\(filteredSuffix)")
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        } else {
                            Text("\(SourceBoxDate.relative(record.lastFetchedAt))\(filteredSuffix)")
                                .font(.system(size: 14))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if editMode {
                // Drag handle (edit mode): drag to reorder, 完成 saves.
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 44, height: 64)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { onDrag($0) }
                            .onEnded { _ in onDragEnd() }
                    )
            } else {
            // Right column: app count on top, enable toggle below it.
            VStack(spacing: 6) {
                if store.refreshing.contains(record.id), appCount == nil {
                    ProgressView()
                        .tint(.white)
                        .frame(height: 30)
                } else if let appCount {
                    Text("\(appCount)")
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
    @State private var importResults: [SourceImportResult] = []
    @State private var importMessage: String?

    private var detectedLinks: [String] { SourceLinkExtractor.extract(urlText) }

    var body: some View {
        NavigationStack {
            Form {
                Section("源地址") {
                    ZStack(alignment: .topLeading) {
                        if urlText.isEmpty {
                            Text("粘贴一个或多个源链接（一行一个，或混在文字里）")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                        }
                        TextEditor(text: $urlText)
                            .frame(minHeight: 88)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    if !detectedLinks.isEmpty {
                        Text("识别到 \(detectedLinks.count) 个链接")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let importMessage {
                        Text(importMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            urlText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                            importMessage = nil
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
                    Button(detectedLinks.count > 1 ? "添加全部（\(detectedLinks.count)）" : "添加") {
                        importFromText()
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !importResults.isEmpty {
                    Section("导入结果") {
                        ForEach(importResults) { result in
                            HStack(spacing: 10) {
                                Image(systemName: resultIcon(result.outcome))
                                    .foregroundStyle(resultColor(result.outcome))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(result.link)
                                        .font(.system(size: 13))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(result.outcome.label)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Text(importSummary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("完成") { dismiss() }
                    }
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

    private func importFromText() {
        let results = store.addSources(fromText: urlText)
        if results.isEmpty {
            importMessage = "没有找到 http(s) 链接，请检查粘贴内容"
            return
        }
        importMessage = nil
        // Single clean add keeps the old one-tap flow; anything else
        // (bulk, duplicates, failures) shows the per-link summary.
        if results.count == 1, results[0].outcome == .added {
            dismiss()
            return
        }
        importResults = results
        urlText = ""
    }

    private var importSummary: String {
        let added = importResults.filter { $0.outcome == .added }.count
        let existing = importResults.filter { $0.outcome == .existing }.count
        let invalid = importResults.filter { if case .invalid = $0.outcome { return true }; return false }.count
        return "成功添加 \(added) · 跳过已存在 \(existing) · 失败 \(invalid)"
    }

    private func resultIcon(_ outcome: SourceImportOutcome) -> String {
        switch outcome {
        case .added: return "checkmark.circle.fill"
        case .existing: return "arrow.uturn.forward.circle.fill"
        case .invalid: return "xmark.circle.fill"
        }
    }

    private func resultColor(_ outcome: SourceImportOutcome) -> Color {
        switch outcome {
        case .added: return .green
        case .existing: return .secondary
        case .invalid: return .red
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
                    if let record, store.filteredCount(for: record) > 0 {
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .foregroundStyle(.secondary)
                            Text("已过滤 \(store.filteredCount(for: record)) 个垃圾条目")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Toggle("显示已过滤", isOn: $store.showFilteredEntries)
                                .font(.system(size: 14))
                                .fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    // Precomputed off-main by the store (grouped + both
                    // sort orders); switching sort is an instant swap.
                    let entries = store.sourceEntries(sourceID, sort: sort)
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
        .onChange(of: sortRaw) { _, _ in revealLimit = 240 }
        .navigationTitle(source?.name ?? record.map { store.sourceName(for: $0) } ?? "软件源")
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
