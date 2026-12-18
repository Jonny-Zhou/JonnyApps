import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct SourcesView: View {
    @EnvironmentObject private var store: SourceStore
    /// Dock re-tap counter for this tab (scroll-to-top, then pop).
    var retapCount: Int = 0
    @State private var editMode: EditMode = .inactive
    @State private var showAdd = false
    @State private var selectedSource: UUID?
    @State private var unlockRecord: SourceRecord?
    @State private var editRecord: SourceRecord?
    @State private var errorRecord: SourceRecord?
    /// Working order while editing; committed on 完成 (exit saves).
    @State private var draftOrder: [UUID] = []
    @State private var draggingID: UUID?
    @State private var dragTranslation: CGFloat = 0
    @State private var dragStartIndex = 0
    @State private var dragTargetIndex = 0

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
                    TabTopAnchor()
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
                        .zIndex(draggingID == record.id ? 2 : 0)
                        .animation(.snappy(duration: 0.2), value: dragTargetIndex)
                        .modifier(SourceCardMenu(
                            enabled: editMode != .active,
                            hasError: record.lastError != nil,
                            onCopy: { UIPasteboard.general.string = record.urlString },
                            onEdit: { editRecord = record },
                            onRefresh: { Task { await store.refreshSource(record.id, force: true) } },
                            onErrorDetail: { errorRecord = record },
                            onDelete: { store.deleteSource(record) }
                        ))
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
            .sheet(item: $editRecord) { record in
                EditSourceSheet(record: record)
            }
            .sheet(item: $errorRecord) { record in
                RefreshErrorSheet(record: record)
            }
            .refreshable {
                await store.refreshAll(force: true)
            }
            // Re-tap: scroll to top; at the top this page already is
            // the tab root. While a detail page is pushed it owns
            // the re-tap (scroll detail top, then pop back here).
            .tabRetapScroll(retapCount: retapCount, enabled: selectedSource == nil)
            .navigationBarHidden(true)
            .navigationDestination(item: $selectedSource) { sourceID in
                SourceAppsView(sourceID: sourceID, retapCount: retapCount) {
                    withAnimation { selectedSource = nil }
                }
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

    /// Drag reorder, rebuilt around one rule: the data order never
    /// changes mid-drag. The dragged card is a single lifted view that
    /// follows the finger by offset; cards between the start and target
    /// slots shift one row via animated offset, opening the gap the
    /// dragged card will land in. The move commits once, on release.
    /// (The old build mutated draftOrder mid-drag and compensated with a
    /// remainder offset — layout and offset fought, double-rendering
    /// the card and overlapping neighbours.)
    private func dragChanged(_ record: SourceRecord, _ value: DragGesture.Value) {
        if draggingID == nil {
            draggingID = record.id
            dragStartIndex = draftOrder.firstIndex(of: record.id) ?? 0
            dragTargetIndex = dragStartIndex
        }
        guard draggingID == record.id else { return }
        dragTranslation = value.translation.height
        let target = min(max(dragStartIndex + Int((dragTranslation / rowStep).rounded()), 0), draftOrder.count - 1)
        if target != dragTargetIndex {
            dragTargetIndex = target
        }
    }

    private func dragEnded() {
        guard let draggingID else { return }
        withAnimation(.snappy(duration: 0.22)) {
            if dragTargetIndex != dragStartIndex,
               let current = draftOrder.firstIndex(of: draggingID) {
                draftOrder.move(
                    fromOffsets: IndexSet(integer: current),
                    toOffset: dragTargetIndex > current ? dragTargetIndex + 1 : dragTargetIndex
                )
            }
            self.draggingID = nil
            dragTranslation = 0
            dragTargetIndex = dragStartIndex
        }
    }

    /// Dragged card: full finger translation. Cards between start and
    /// target: one row toward the start slot (animated by the
    /// dragTargetIndex animation on the row). Everyone else: 0.
    private func dragOffset(for record: SourceRecord) -> CGFloat {
        guard let draggingID else { return 0 }
        if record.id == draggingID { return dragTranslation }
        guard let index = draftOrder.firstIndex(of: record.id) else { return 0 }
        if dragTargetIndex > dragStartIndex, index > dragStartIndex, index <= dragTargetIndex {
            return -rowStep
        }
        if dragTargetIndex < dragStartIndex, index < dragStartIndex, index >= dragTargetIndex {
            return rowStep
        }
        return 0
    }
}

/// Long-press menu for a source card. In edit mode the modifier returns
/// the card untouched — registering a contextMenu with empty content
/// still creates a preview interaction, which ghost-rendered the card
/// during drags.
private struct SourceCardMenu: ViewModifier {
    var enabled: Bool
    var hasError: Bool
    var onCopy: () -> Void
    var onEdit: () -> Void
    var onRefresh: () -> Void
    var onErrorDetail: () -> Void
    var onDelete: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu {
                Button(action: onCopy) {
                    Label("复制地址", systemImage: "doc.on.doc")
                }
                Button(action: onEdit) {
                    Label("编辑", systemImage: "pencil")
                }
                Button(action: onRefresh) {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                if hasError {
                    Button(action: onErrorDetail) {
                        Label("查看刷新错误", systemImage: "exclamationmark.triangle")
                    }
                }
                Button(role: .destructive, action: onDelete) {
                    Label("删除", systemImage: "trash")
                }
            }
        } else {
            content
        }
    }
}

struct SourceCard: View {
    @EnvironmentObject private var store: SourceStore
    var record: SourceRecord
    var editMode: Bool
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    var onTap: () -> Void

    @State private var statusWidth: CGFloat = 0
    @State private var showUpdated = false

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

    /// Second line of the card: refresh state first, then the transient
    /// 已更新 confirmation, then failure / lock / freshness.
    private var statusLine: (text: String, color: Color) {
        let hasData = store.payloads[record.id] != nil || store.metadata[record.id] != nil
        if store.refreshing.contains(record.id) {
            return (hasData ? refreshStatusText : "刷新中…", .white.opacity(0.85))
        }
        if showUpdated, let finished = store.refreshFinishedAt[record.id] {
            return ("已更新 \(Self.timeText(finished))\(filteredSuffix)", .white.opacity(0.9))
        }
        if let error = record.lastError {
            return (hasData ? "缓存数据 · 刷新失败（\(error)）" : error, .yellow)
        }
        if store.isStoreSource(record), store.lockedCount(for: record) > 0 {
            return ("\(store.lockedCount(for: record)) 个软件需解锁 · \(SourceBoxDate.relative(record.lastFetchedAt))\(filteredSuffix)", .white.opacity(0.85))
        }
        return ("\(SourceBoxDate.relative(record.lastFetchedAt))\(filteredSuffix)", .white.opacity(0.75))
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    /// Third line: the source address (local files show their name).
    private var urlLineText: String {
        if record.isLocalFile {
            return "本地文件 · \(record.urlString.replacingOccurrences(of: "local://", with: ""))"
        }
        return record.urlString
    }

    var body: some View {
        // Metadata fallbacks keep name/icon/tint/count correct before the
        // payload finishes loading (or if its cache is damaged).
        let tintHex = store.sourceTint(for: record)
        let tint = tintHex != nil ? Color(hex: tintHex) : Color.fallbackTint(for: record.urlString)
        let appCount = store.appCount(for: record)
        HStack(alignment: .center, spacing: 14) {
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
                    // Three-line text block （名称 / 状态 / 链接）, vertically
                    // centered against the icon.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.sourceName(for: record))
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(statusLine.text)
                            .font(.system(size: 13))
                            .foregroundStyle(statusLine.color)
                            .lineLimit(1)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.width
                            } action: { width in
                                statusWidth = width
                            }
                        // Address line: single line, tail-truncated to the
                        // status line's width.
                        Text(urlLineText)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: statusWidth > 0 ? statusWidth : nil, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editMode)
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
        .frame(height: 96, alignment: .center)
        .background(tint.opacity(record.enabled ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .saturation(record.enabled ? 1 : 0.35)
        .task(id: store.refreshFinishedAt[record.id]) {
            guard store.refreshFinishedAt[record.id] != nil else { return }
            showUpdated = true
            try? await Task.sleep(for: .seconds(8))
            showUpdated = false
        }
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
    /// Dock re-tap counter: scroll this detail page to top first,
    /// then pop back to the sources root via onPopToRoot.
    var retapCount: Int = 0
    var onPopToRoot: () -> Void = {}
    @State private var revealLimit = 240
    @State private var showUnlock = false
    @State private var showErrorDetail = false

    private var layout: CatalogLayout { CatalogLayout(rawValue: layoutRaw) ?? .banner }
    private var sort: CatalogSort { CatalogSort(rawValue: sortRaw) ?? .defaultOrder }

    var body: some View {
        let source = store.payloads[sourceID]
        let record = store.records.first { $0.id == sourceID }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                TabTopAnchor()
                if let source {
                    if store.refreshing.contains(sourceID) {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(store.refreshProgress[sourceID].map { "正在刷新… \(Int($0 * 100))%" } ?? "正在刷新…")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let record, let error = record.lastError {
                        // Cached data stays on screen; the failure is a
                        // banner with the full reason one tap away.
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("刷新失败（\(error)）")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("正在显示缓存数据")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("详情") { showErrorDetail = true }
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                                .buttonStyle(.plain)
                            Button("重试") {
                                Task { await store.refreshSource(sourceID, force: true) }
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    if source.isStore, let record {
                        let stats = store.unlockStats(for: record)
                        if stats.locked > 0 {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(stats.locked) 个软件待解锁")
                                        .font(.system(size: 15, weight: .semibold))
                                    Text(stats.downloadable > 0
                                         ? "已绑定 · \(stats.downloadable) 个软件可下载"
                                         : "绑定 UDID 解锁后即可下载")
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
                        } else if stats.downloadable > 0 {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.open.fill")
                                    .foregroundStyle(.green)
                                Text("已绑定 · \(stats.downloadable) 个软件可下载")
                                    .font(.system(size: 15, weight: .semibold))
                                Spacer()
                            }
                            .padding(12)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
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
                    // Before the rebuild lands, entries build straight
                    // from the cached payload — never a blank page.
                    let entries = store.sourceEntriesOrFallback(sourceID, sort: sort)
                    if entries.isEmpty {
                        if store.catalogUpdating {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在整理软件列表…")
                                    .font(.system(size: 15))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        } else {
                            EmptyStateView(
                                symbol: "tray",
                                title: "暂无可显示的软件",
                                message: (record.map { store.filteredCount(for: $0) } ?? 0) > 0
                                    ? "条目已被垃圾过滤隐藏，可打开上方「显示已过滤」查看"
                                    : "这个源目前没有可显示的软件"
                            )
                        }
                    }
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
                            .onAppear {
                                IconCache.shared.prefetch(entries[revealLimit..<min(entries.count, revealLimit + 240)].compactMap { $0.app.iconURL })
                                revealLimit += 240
                            }
                    }
                } else if !store.cacheLoaded {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在载入缓存…")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else {
                    VStack(spacing: 16) {
                        EmptyStateView(
                            symbol: "exclamationmark.triangle",
                            title: "源数据不可用",
                            message: record?.lastError.map { "刷新失败（\($0)），且没有可用缓存" } ?? "没有可用缓存，请刷新重试"
                        )
                        HStack(spacing: 12) {
                            Button("重新刷新") {
                                Task { await store.refreshSource(sourceID, force: true) }
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                            .buttonStyle(.plain)
                            if record?.lastError != nil {
                                Button("查看错误详情") { showErrorDetail = true }
                                    .font(.system(size: 15, weight: .semibold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 9)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 110)
        }
        .onChange(of: sortRaw) { _, _ in revealLimit = 240 }
        .task(id: store.catalogGeneration) {
            IconCache.shared.prefetch(store.sourceEntriesOrFallback(sourceID, sort: sort).prefix(240).compactMap { $0.app.iconURL })
        }
        .navigationTitle(record.map { store.sourceName(for: $0) } ?? source?.name ?? "软件源")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            // Separate items: one shared item merges the two glass
            // capsules into a single colliding blob.
            ToolbarItem(placement: .topBarTrailing) {
                SortToggleButton()
            }
            ToolbarItem(placement: .topBarTrailing) {
                LayoutToggleButton()
            }
        }
        .refreshable {
            await store.refreshSource(sourceID, force: true)
        }
        .tabRetapScroll(retapCount: retapCount, onPopToRoot: onPopToRoot)
        .sheet(isPresented: $showUnlock) {
            if let record {
                UnlockSheet(record: record)
            }
        }
        .sheet(isPresented: $showErrorDetail) {
            if let record {
                RefreshErrorSheet(record: record)
            }
        }
    }
}

/// Full refresh-failure detail: error code, reason, every host tried.
/// Copyable, with a retry that force-refreshes the source.
struct RefreshErrorSheet: View {
    @EnvironmentObject private var store: SourceStore
    @Environment(\.dismiss) private var dismiss
    var record: SourceRecord
    @State private var copied = false

    private var liveRecord: SourceRecord {
        store.records.first { $0.id == record.id } ?? record
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 22))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.sourceName(for: liveRecord))
                                .font(.system(size: 17, weight: .semibold))
                            Text(liveRecord.lastError ?? "刷新失败")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(liveRecord.lastErrorDetail ?? liveRecord.lastError ?? "没有更多详情")
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = liveRecord.lastErrorDetail ?? liveRecord.lastError ?? ""
                            copied = true
                        } label: {
                            Label(copied ? "已复制" : "复制详情", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 15, weight: .semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.accentColor.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            Task { await store.refreshSource(record.id, force: true) }
                            dismiss()
                        } label: {
                            Label("重新刷新", systemImage: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .navigationTitle("刷新错误")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Edit a source: custom display name and address. Saving a new address
/// force-refreshes; the cached payload stays visible until it lands.
struct EditSourceSheet: View {
    @EnvironmentObject private var store: SourceStore
    @Environment(\.dismiss) private var dismiss
    var record: SourceRecord
    @State private var nameText: String = ""
    @State private var urlText: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("源名称") {
                    TextField(store.payloads[record.id]?.name ?? "自定义名称（留空用源自带名称）", text: $nameText)
                        .autocorrectionDisabled()
                }
                Section("源地址") {
                    TextField("https://…", text: $urlText)
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                        .font(.system(size: 14, design: .monospaced))
                        .disabled(record.isLocalFile)
                    if record.isLocalFile {
                        Text("本地文件源不能改地址")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("编辑软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.updateSource(record, customName: nameText, urlString: urlText)
                        dismiss()
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                nameText = record.customName ?? ""
                urlText = record.urlString
            }
        }
    }
}
