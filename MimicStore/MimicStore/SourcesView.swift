//
//  SourcesView.swift
//  MimicStore
//
//  MimicStore — 以 TrollStore 式面板管理客体应用的容器
//  Copyright (C) 2026 Jonny
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU Affero General Public License for more details.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 源

/// 目录中的一个条目：某个源里的一个应用（同一应用可出现在多个源）。
/// sortDate / searchKey 在后台重建时预计算，界面过滤与排序不再重复解析。
struct SourceCatalogEntry: Identifiable {
    let source: SubscribedSource
    let sourceName: String
    let app: AltSourceApp
    var sortDate: Date = .distantPast
    var searchKey: String = ""

    var id: String { "\(source.id.uuidString)|\(app.bundleIdentifier)" }
    var latest: AltSourceVersion? { app.latestVersion }
}

private enum SourceSegment: Int, CaseIterable {
    case software, updates, downloads

    var title: String {
        switch self {
        case .software: return "软件"
        case .updates: return "更新"
        case .downloads: return "下载"
        }
    }
}

struct SourcesView: View {
    @EnvironmentObject var store: MimicStoreStore

    @AppStorage("mimicSourceDisplayMode") private var displayMode: Int = 2
    @AppStorage("mimicSourceLastListMode") private var lastListMode: Int = 2
    @AppStorage("mimicSourceLastGridMode") private var lastGridMode: Int = 3

    @State private var segment: SourceSegment = .software
    @State private var selectedSourceID: UUID?
    @State private var searchText = ""

    /// 派生数据在输入变化时重算一次存好，body 里只读，不再每次渲染全量过滤/排序。
    @State private var visibleEntries: [SourceCatalogEntry] = []
    @State private var updateItems: [UpdateItem] = []

    @State private var showAdd = false
    @State private var newSourceURL = ""
    @State private var pendingDeleteSource: SubscribedSource?
    @State private var detailEntry: SourceCatalogEntry?
    @State private var showSideStoreToast = false
    @State private var errorText: String?

    // MARK: 派生数据（输入变化时重算，见 recomputeDerived）

    /// 有可用更新的已装应用：每个应用取所有源里版本最高的一条。
    private struct UpdateItem: Identifiable {
        let installed: MimicApp
        let entry: SourceCatalogEntry
        var id: UUID { installed.id }
    }

    private var activeDownloadCount: Int {
        store.sourceDownloads.filter {
            $0.state == .downloading || $0.state == .installing
        }.count
    }

    private func count(for source: SubscribedSource) -> Int? {
        store.catalogs[source.id]?.apps.count
    }

    private var isRefreshingAny: Bool { !store.loadingSourceIDs.isEmpty }

    /// 目录、筛选、搜索或已装列表变化时重算派生数据。
    /// 条目已在后台排好序，这里只做线性过滤，不再排序、不再解析日期。
    private func recomputeDerived() {
        var entries = store.catalogEntries
        if let selectedSourceID {
            entries = entries.filter { $0.source.id == selectedSourceID }
        }
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            entries = entries.filter { $0.searchKey.contains(query) }
        }
        visibleEntries = entries

        // 更新列表：按 bundleIdentifier 建索引后逐个已装应用查最高版本。
        var byBundleID: [String: [SourceCatalogEntry]] = [:]
        for entry in store.catalogEntries {
            byBundleID[entry.app.bundleIdentifier, default: []].append(entry)
        }
        var updates: [UpdateItem] = []
        for installed in store.apps {
            let candidates = (byBundleID[installed.bundleIdentifier] ?? []).filter {
                SourceVersion.isNewer($0.latest, than: installed)
            }
            if let best = candidates.max(by: {
                SourceVersion.compare($0.latest?.version ?? "", $1.latest?.version ?? "") == .orderedAscending
            }) {
                updates.append(UpdateItem(installed: installed, entry: best))
            }
        }
        updateItems = updates.sorted {
            $0.installed.name.localizedStandardCompare($1.installed.name) == .orderedAscending
        }
    }

    // MARK: 界面

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                segmentBar
                if segment != .downloads {
                    sourceChips
                }
                Divider()
                content
            }
            .navigationTitle("源")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 0) {
                        Button { showAdd = true } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 19, weight: .semibold))
                                .frame(width: 54, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("添加源")
                        SideStorePlaceholderButton { showSideStoreToast = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 0) {
                        Button {
                            Task { await store.refreshSources(force: true) }
                        } label: {
                            Group {
                                if isRefreshingAny {
                                    ProgressView()
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 19, weight: .semibold))
                                }
                            }
                            .frame(width: 54, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("刷新源")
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
            .searchable(text: $searchText, prompt: "搜索应用")
            .alert("添加源", isPresented: $showAdd) {
                TextField("源地址（apps.json 的 URL）", text: $newSourceURL)
                    .keyboardType(.URL).autocorrectionDisabled()
                Button("添加") {
                    let url = newSourceURL
                    newSourceURL = ""
                    store.addSource(urlString: url)
                    Task { await store.refreshSources(force: false) }
                }
                Button("取消", role: .cancel) { newSourceURL = "" }
            }
            .confirmationDialog("删除源「\(pendingDeleteSource?.name ?? "")」？",
                                isPresented: Binding(get: { pendingDeleteSource != nil },
                                                     set: { if !$0 { pendingDeleteSource = nil } }),
                                titleVisibility: .visible) {
                Button("删除源", role: .destructive) {
                    if let source = pendingDeleteSource {
                        if selectedSourceID == source.id { selectedSourceID = nil }
                        store.removeSource(source)
                    }
                    pendingDeleteSource = nil
                }
                Button("取消", role: .cancel) { pendingDeleteSource = nil }
            }
            .sheet(item: $detailEntry) { entry in
                SourceAppDetailView(entry: entry)
            }
            .alert("出错了", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .task {
                // 缓存先行、后台刷新；加载全程不阻塞界面，分段与页签照常可点。
                store.ensureCatalogsLoaded()
                recomputeDerived()
            }
            .onChange(of: store.catalogRevision) { _, _ in recomputeDerived() }
            .onChange(of: selectedSourceID) { _, _ in recomputeDerived() }
            .onChange(of: store.apps) { _, _ in recomputeDerived() }
            .task(id: searchText) {
                // 搜索防抖：停顿 250ms 后再过滤，避免逐字全量扫描。
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                recomputeDerived()
            }
        }
    }

    // MARK: 分段

    private var segmentBar: some View {
        HStack(spacing: 4) {
            ForEach(SourceSegment.allCases, id: \.self) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { segment = item }
                } label: {
                    Text(segmentLabel(item))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .foregroundStyle(segment == item ? Color.white : Color.primary)
                        .background(segment == item ? Color.accentColor : Color.clear,
                                    in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.secondary.opacity(0.12), in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func segmentLabel(_ item: SourceSegment) -> String {
        switch item {
        case .software: return "软件"
        case .updates: return "更新 (\(updateItems.count))"
        case .downloads: return "下载 (\(activeDownloadCount))"
        }
    }

    // MARK: 源筛选 chips

    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部源", count: store.catalogEntries.count, iconURL: nil,
                     selected: selectedSourceID == nil, loading: false, failed: false) {
                    selectedSourceID = nil
                }
                ForEach(store.sources) { source in
                    chip(title: displayName(for: source),
                         count: count(for: source),
                         iconURL: store.catalogs[source.id]?.iconURL,
                         selected: selectedSourceID == source.id,
                         loading: store.loadingSourceIDs.contains(source.id),
                         failed: store.catalogErrors[source.id] != nil
                            && store.catalogs[source.id] == nil) {
                        selectedSourceID = source.id
                    }
                    .contextMenu {
                        Button {
                            Task { await store.refreshSource(source) }
                        } label: { Label("刷新此源", systemImage: "arrow.clockwise") }
                        Button {
                            UIPasteboard.general.string = source.urlString
                        } label: { Label("复制源地址", systemImage: "doc.on.doc") }
                        Divider()
                        Button(role: .destructive) {
                            pendingDeleteSource = source
                        } label: { Label("删除源", systemImage: "trash") }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private func displayName(for source: SubscribedSource) -> String {
        if let name = store.catalogs[source.id]?.name, !name.isEmpty { return name }
        return source.name.isEmpty ? "未命名源" : source.name
    }

    private func chip(title: String, count: Int?, iconURL: String?, selected: Bool,
                      loading: Bool, failed: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if loading {
                    ProgressView().controlSize(.small)
                } else if failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else if let iconURL, let url = URL(string: iconURL) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Text(count.map { "\(title) (\($0))" } ?? title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.12),
                        in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        switch segment {
        case .software: softwareContent
        case .updates: updatesContent
        case .downloads: downloadsContent
        }
    }

    @ViewBuilder
    private var softwareContent: some View {
        if store.sources.isEmpty {
            ContentUnavailableView {
                Label("还没有订阅源", systemImage: "books.vertical")
            } description: {
                Text("添加 AltStore 格式的软件源后，应用会出现在这里。")
            } actions: {
                Button("添加源") { showAdd = true }
            }
        } else if visibleEntries.isEmpty && (!store.catalogCacheReady || isRefreshingAny)
                    && store.catalogEntries.isEmpty {
            // 首次加载且无缓存：只占内容区，分段/chips/页签照常可点。
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载源…").font(.subheadline).foregroundStyle(.secondary)
                Text("加载在后台进行，可先切换到其他页签。")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleEntries.isEmpty {
            ContentUnavailableView {
                Label("没有应用", systemImage: "magnifyingglass")
            } description: {
                Text(loadErrorSummary ?? "换个源或搜索词试试。")
            } actions: {
                if loadErrorSummary != nil {
                    Button("重新加载") {
                        Task { await store.refreshSources(force: true) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if isRefreshingAny {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在后台刷新源…")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let loadErrorSummary {
                        Label(loadErrorSummary, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    catalogGrid(entries: visibleEntries)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .animation(.easeInOut(duration: 0.25), value: displayMode)
        }
    }

    private var loadErrorSummary: String? {
        let failed = store.catalogErrors.filter { store.catalogs[$0.key] == nil }
        guard !failed.isEmpty else { return nil }
        let parts = store.sources.compactMap { source -> String? in
            guard let reason = failed[source.id] else { return nil }
            return "\(displayName(for: source))（\(reason)）"
        }
        return "源加载失败：\(parts.joined(separator: "、"))，点右上角刷新重试。"
    }

    @ViewBuilder
    private func catalogGrid(entries: [SourceCatalogEntry]) -> some View {
        switch displayMode {
        case 1:
            LazyVStack(spacing: 12) {
                ForEach(entries) { entry in
                    SourceAppCard(entry: entry, style: .row, errorText: $errorText)
                        .onTapGesture { detailEntry = entry }
                }
            }
        case 2:
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(entries) { entry in
                    SourceAppCard(entry: entry, style: .card, errorText: $errorText)
                        .onTapGesture { detailEntry = entry }
                }
            }
        default:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14),
                                     count: min(max(displayMode, 3), 5)), spacing: 18) {
                ForEach(entries) { entry in
                    SourceAppCard(entry: entry, style: .grid, errorText: $errorText)
                        .onTapGesture { detailEntry = entry }
                }
            }
        }
    }

    @ViewBuilder
    private var updatesContent: some View {
        if updateItems.isEmpty {
            ContentUnavailableView("没有可用更新", systemImage: "checkmark.circle",
                                   description: Text(store.catalogEntries.isEmpty
                                       ? "源还在加载，加载完成后这里会列出可更新的应用。"
                                       : "已安装应用都是源里的最新版。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(updateItems) { item in
                        SourceAppCard(entry: item.entry, style: .row, errorText: $errorText,
                                      updateFrom: item.installed.version)
                            .onTapGesture { detailEntry = item.entry }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
    }

    @ViewBuilder
    private var downloadsContent: some View {
        if store.sourceDownloads.isEmpty {
            ContentUnavailableView("还没有下载", systemImage: "arrow.down.circle",
                                   description: Text("在「软件」里点获取，下载进度会出现在这里。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(store.sourceDownloads) { record in
                    downloadRow(record)
                }
            }
            .listStyle(.plain)
        }
    }

    private func downloadRow(_ record: SourceDownload) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: record.iconURL.flatMap { URL(string: $0) }) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "app.fill").foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 3) {
                Text(record.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(downloadStateText(record))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            switch record.state {
            case .downloading, .installing:
                ProgressView()
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Button("重试") { retry(record) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func downloadStateText(_ record: SourceDownload) -> String {
        let time = record.updatedAt.formatted(date: .omitted, time: .shortened)
        switch record.state {
        case .downloading: return "正在下载 · \(record.sourceName) · \(time)"
        case .installing: return "正在安装 · \(record.sourceName) · \(time)"
        case .done: return "已安装 \(record.version) · \(record.sourceName) · \(time)"
        case .failed(let detail): return "失败：\(detail)"
        }
    }

    private func retry(_ record: SourceDownload) {
        let app = AltSourceApp(name: record.name, bundleIdentifier: record.bundleIdentifier,
                               developerName: nil, subtitle: nil, localizedDescription: nil,
                               description: nil, iconURL: record.iconURL,
                               versions: [AltSourceVersion(version: record.version, buildVersion: nil,
                                                            date: nil, downloadURL: record.downloadURL,
                                                            size: nil, minOSVersion: nil)],
                               version: nil, downloadURL: nil, size: nil)
        Task {
            do {
                _ = try await store.downloadAndInstall(sourceApp: app, sourceName: record.sourceName)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

// MARK: - 源应用卡片

enum SourceCardStyle {
    case row, card, grid
}

struct SourceAppCard: View {
    @EnvironmentObject var store: MimicStoreStore
    let entry: SourceCatalogEntry
    let style: SourceCardStyle
    @Binding var errorText: String?
    var updateFrom: String? = nil

    private var installed: MimicApp? {
        store.apps.first { $0.bundleIdentifier == entry.app.bundleIdentifier }
    }

    var body: some View {
        switch style {
        case .row: rowBody
        case .card: cardBody
        case .grid: gridBody
        }
    }

    private var rowBody: some View {
        HStack(alignment: .top, spacing: 12) {
            iconWithVersion(size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.app.name)
                    .font(.headline).lineLimit(1)
                Text(metaText)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                sourceBadge
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Spacer()
                SourceActionButton(entry: entry, errorText: $errorText)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                iconWithVersion(size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.app.name)
                        .font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(metaText)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            sourceBadge
            HStack {
                if let updateFrom {
                    Text("\(updateFrom) → \(entry.latest?.version ?? "")")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                SourceActionButton(entry: entry, errorText: $errorText)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }

    private var gridBody: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                iconImage(size: geo.size.width * 0.72)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .aspectRatio(1, contentMode: .fit)
            Text(entry.app.name)
                .font(.caption).lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(minHeight: 30, alignment: .top)
            Text(entry.latest?.version ?? "")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            SourceActionButton(entry: entry, errorText: $errorText, compact: true)
        }
        .contentShape(Rectangle())
    }

    private var cardBackground: Color {
        SourceBadgeColor.color(for: entry.sourceName).opacity(0.10)
    }

    private var metaText: String {
        var parts: [String] = []
        if let date = SourceDate.shortText(entry.latest?.date) { parts.append(date) }
        if let size = entry.latest?.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if parts.isEmpty, let subtitle = entry.app.subtitle { return subtitle }
        return parts.joined(separator: " · ")
    }

    private var sourceBadge: some View {
        Text(entry.sourceName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(SourceBadgeColor.color(for: entry.sourceName), in: Capsule())
    }

    private func iconWithVersion(size: CGFloat) -> some View {
        VStack(spacing: 4) {
            iconImage(size: size)
            Text(entry.latest?.version ?? "")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func iconImage(size: CGFloat) -> some View {
        AsyncImage(url: entry.app.iconURL.flatMap { URL(string: $0) }) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Color.secondary.opacity(0.12)
                Image(systemName: "app.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }
}

/// 获取 / 更新 / 打开 胶囊按钮（含下载中状态）。
struct SourceActionButton: View {
    @EnvironmentObject var store: MimicStoreStore
    let entry: SourceCatalogEntry
    @Binding var errorText: String?
    var compact: Bool = false

    private var installed: MimicApp? {
        store.apps.first { $0.bundleIdentifier == entry.app.bundleIdentifier }
    }

    private var activeDownload: SourceDownload? {
        store.sourceDownloads.first {
            $0.bundleIdentifier == entry.app.bundleIdentifier
                && $0.sourceName == entry.sourceName
                && ($0.state == .downloading || $0.state == .installing)
        }
    }

    var body: some View {
        if let activeDownload {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                if !compact {
                    Text(activeDownload.state == .downloading ? "下载中" : "安装中")
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(.horizontal, compact ? 10 : 14).padding(.vertical, compact ? 5 : 7)
            .background(Color.secondary.opacity(0.15), in: Capsule())
        } else if let installed {
            if SourceVersion.isNewer(entry.latest, than: installed) {
                capsuleButton("更新", filled: true) { install() }
            } else {
                capsuleButton("打开", filled: false) { open(installed) }
            }
        } else {
            capsuleButton("获取", filled: true) { install() }
        }
    }

    private func capsuleButton(_ title: String, filled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .padding(.horizontal, compact ? 12 : 18)
                .padding(.vertical, compact ? 5 : 7)
                .background(filled ? Color.accentColor : Color.secondary.opacity(0.15),
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func install() {
        Task {
            do {
                _ = try await store.downloadAndInstall(sourceApp: entry.app,
                                                       sourceName: entry.sourceName)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func open(_ app: MimicApp) {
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
}

// MARK: - 源应用详情

struct SourceAppDetailView: View {
    @EnvironmentObject var store: MimicStoreStore
    @Environment(\.dismiss) var dismiss
    let entry: SourceCatalogEntry

    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AsyncImage(url: entry.app.iconURL.flatMap { URL(string: $0) }) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "app.fill").foregroundStyle(.secondary)
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.app.name).font(.title3.bold())
                            if let developer = entry.app.developerName, !developer.isEmpty {
                                Text(developer).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text(entry.app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    SourceActionButton(entry: entry, errorText: $errorText)
                }

                if let description = entry.app.localizedDescription ?? entry.app.description,
                   !description.isEmpty {
                    Section("介绍") {
                        Text(description).font(.subheadline)
                    }
                } else if let subtitle = entry.app.subtitle, !subtitle.isEmpty {
                    Section("介绍") {
                        Text(subtitle).font(.subheadline)
                    }
                }

                Section("信息") {
                    LabeledContent("版本", value: entry.latest?.version ?? "—")
                    if let date = SourceDate.fullText(entry.latest?.date) {
                        LabeledContent("发布日期", value: date)
                    }
                    if let size = entry.latest?.size {
                        LabeledContent("大小",
                                       value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    }
                    if let minOS = entry.latest?.minOSVersion, !minOS.isEmpty {
                        LabeledContent("最低系统", value: "iOS \(minOS)")
                    }
                    LabeledContent("来源", value: entry.sourceName)
                    if let installed = store.apps.first(where: { $0.bundleIdentifier == entry.app.bundleIdentifier }) {
                        LabeledContent("已安装版本", value: installed.version)
                    }
                }
            }
            .navigationTitle(entry.app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .alert("出错了", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorText ?? "") }
        }
    }
}

// MARK: - 工具

enum SourceDate {
    // 格式化器全局复用：源条目上万时逐条新建格式化器是卡死元凶之一。
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private static let dayOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
    private static let shortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        if let date = fractionalFormatter.date(from: text) { return date }
        if let date = plainFormatter.date(from: text) { return date }
        return dayOnlyFormatter.date(from: text)
    }

    static func shortText(_ text: String?) -> String? {
        guard let date = parse(text) else { return nil }
        return shortFormatter.string(from: date)
    }

    static func fullText(_ text: String?) -> String? {
        guard let date = parse(text) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

enum SourceVersion {
    /// 按点分数字段比较版本号（"2.0.1" > "2.0"），非数字段退回字符串比较。
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lParts = lhs.split(separator: ".").map(String.init)
        let rParts = rhs.split(separator: ".").map(String.init)
        for index in 0..<max(lParts.count, rParts.count) {
            let l = index < lParts.count ? lParts[index] : "0"
            let r = index < rParts.count ? rParts[index] : "0"
            if let ln = Int(l), let rn = Int(r) {
                if ln != rn { return ln < rn ? .orderedAscending : .orderedDescending }
            } else if l != r {
                return l < r ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }

    static func isNewer(_ latest: AltSourceVersion?, than installed: MimicApp) -> Bool {
        guard let latest else { return false }
        let result = compare(latest.version, installed.version)
        if result != .orderedSame { return result == .orderedDescending }
        if let build = latest.buildVersion, !build.isEmpty, !installed.buildVersion.isEmpty {
            return compare(build, installed.buildVersion) == .orderedDescending
        }
        return false
    }
}

enum SourceBadgeColor {
    private static let palette: [Color] = [
        .blue, .purple, .pink, .orange, .green, .teal, .indigo, .brown
    ]

    static func color(for name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }
}

// MARK: - 配置

struct SettingsView: View {
    @EnvironmentObject var store: MimicStoreStore

    // 证书状态
    @State private var hasCert = false
    @State private var certTeam: String?
    @State private var certExpiry: Date?
    @State private var certName: String?

    // 导入流程
    @State private var showImporter = false
    @State private var pendingCertData: Data?
    @State private var showPasswordAlert = false
    @State private var passwordInput = ""

    @State private var isWorking = false
    @State private var notice: String?
    @State private var showLog = false
    @State private var logText = ""

    // 免 JIT 模式：安装来源与外部 JIT 启用器地址
    @State private var installer: InstallerKind = .unknown
    @AppStorage("mimicJITServerAddress") private var jitServerAddress = ""

    private var refreshButtonTitle: String {
        switch installer {
        case .sideStore:
            return hasCert ? "刷新来自 SideStore 的证书" : "从 SideStore 导入证书"
        case .altStore:
            return hasCert ? "刷新来自 AltStore 的证书" : "从 AltStore 导入证书"
        case .unknown:
            return "从 SideStore 导入证书"
        }
    }

    private var versionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.5"
    }

    var body: some View {
        NavigationStack {
            List {
                if HostEnvironment.isGuestHosted {
                    Section {
                        Label(HostEnvironment.guestHostedNotice, systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    } header: {
                        Text("容器内运行")
                    }
                }

                Section {
                    if hasCert {
                        LabeledContent("状态", value: "已导入")
                        if let certTeam, !certTeam.isEmpty {
                            LabeledContent("团队", value: certTeam)
                        }
                        if let certName, !certName.isEmpty {
                            LabeledContent("证书", value: certName)
                        }
                        if let certExpiry {
                            LabeledContent("过期时间",
                                           value: certExpiry.formatted(date: .abbreviated, time: .shortened))
                        }
                        if certTeam == nil {
                            Text("证书已保存但无法解析，密码可能不对，请重新导入。")
                                .font(.subheadline).foregroundStyle(.orange)
                        }
                    } else {
                        LabeledContent("状态", value: "未导入")
                        Text("打开应用前需要签名证书。导入与 SideStore 相同的 P12 证书即可。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label("导入证书（.p12）", systemImage: "key")
                    }
                    Button {
                        Task { await refreshCertificateFromInstaller() }
                    } label: {
                        Label(refreshButtonTitle, systemImage: "arrow.down.doc")
                    }
                    NavigationLink {
                        JITLessDiagnoseView()
                    } label: {
                        Label("免 JIT 模式诊断", systemImage: "stethoscope")
                    }
                    Button {
                        Task { await resignAll() }
                    } label: {
                        Label("重新签名全部应用", systemImage: "signature")
                    }
                    Button {
                        logText = SignLog.readAll()
                        showLog = true
                    } label: {
                        Label("查看签名日志", systemImage: "doc.text")
                    }
                    if hasCert {
                        Button(role: .destructive) {
                            CertificateStore.clear()
                            refreshCertStatus()
                            notice = "证书已删除。已签名的应用不受影响，新安装的应用将标记为待签名。"
                        } label: {
                            Label("删除证书", systemImage: "trash")
                        }
                    }
                    if isWorking {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("处理中…").foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("免 JIT 模式")
                } footer: {
                    Text("客体以免 JIT 模式运行：安装时用证书签名，运行时不需要 JIT 权限。证书应与安装 MimicStore 的签名工具一致。")
                }

                Section {
                    LabeledContent("状态", value: "未启用（免 JIT 模式）")
                    TextField("地址", text: $jitServerAddress, prompt: Text("http://x.x.x.x:8080"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("JIT")
                } footer: {
                    Text("外部 JIT 启用器地址（预留）：当前版本客体统一以免 JIT 模式运行，填写地址不会改变运行方式。")
                }

                Section("运行状态") {
                    LabeledContent("正在运行", value: "\(store.runningIDs.count) 个应用")
                    LabeledContent("待签名", value: "\(store.needsSignIDs.count) 个应用")
                }

                Section("关于") {
                    LabeledContent("版本", value: versionText)
                    LabeledContent("已安装应用", value: "\(store.apps.count) 个")
                    LabeledContent("订阅源", value: "\(store.sources.count) 个")
                }
                Section("数据位置") {
                    Text("应用包与数据在「文件」App 的 MimicStore/Apps 文件夹下，可直接查看与备份。注入模块在「模块」页统一管理，文件存放在 MimicStore/Modules 文件夹。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("配置")
            .onAppear {
                installer = InstallerDetector.detect()
                refreshCertStatus()
            }
            .onChange(of: store.certificateVersion) { _, _ in
                refreshCertStatus()
                notice = "证书已更新。"
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [UTType(filenameExtension: "p12") ?? .data,
                                      UTType(filenameExtension: "pfx") ?? .data],
                allowsMultipleSelection: false
            ) { result in
                handleCertPick(result)
            }
            .alert("输入证书密码", isPresented: $showPasswordAlert) {
                SecureField("P12 密码", text: $passwordInput)
                Button("导入") {
                    let data = pendingCertData
                    let password = passwordInput
                    passwordInput = ""
                    pendingCertData = nil
                    if let data {
                        Task { await importCertificate(data: data, password: password) }
                    }
                }
                Button("取消", role: .cancel) {
                    passwordInput = ""
                    pendingCertData = nil
                }
            } message: {
                Text("密码只保存在本机 App Group 里，用于给客体应用签名。")
            }
            .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(notice ?? "")
            }
            .sheet(isPresented: $showLog) {
                NavigationStack {
                    ScrollView {
                        Text(logText.isEmpty ? "（暂无签名日志）" : logText)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle("签名日志")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(item: logText) {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        ToolbarItem(placement: .topBarLeading) {
                            Button("完成") { showLog = false }
                        }
                    }
                }
            }
        }
    }

    // MARK: 证书操作

    private func refreshCertStatus() {
        if let info = CertificateStore.info() {
            hasCert = true
            certTeam = info.team
            certExpiry = info.expiry
            certName = info.name
        } else if CertificateStore.hasCertificate {
            hasCert = true
            certTeam = nil
            certExpiry = nil
            certName = nil
        } else {
            hasCert = false
            certTeam = nil
            certExpiry = nil
            certName = nil
        }
    }

    private func handleCertPick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                pendingCertData = try Data(contentsOf: url)
                showPasswordAlert = true
            } catch {
                notice = "读取证书文件失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            notice = "选择证书失败：\(error.localizedDescription)"
        }
    }

    private func importCertificate(data: Data, password: String) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let dict = try MimicSigner.certificateInfo(forData: data, password: password)
            CertificateStore.save(data: data, password: password)
            refreshCertStatus()
            let team = dict["team"] as? String ?? ""
            let test = await testSignCertificate()
            notice = "证书导入成功\(team.isEmpty ? "" : "（团队 \(team)）")。\(test)"
        } catch {
            notice = "导入失败：\(error.localizedDescription)"
        }
    }

    /// 测试签名：把宿主可执行文件拷到临时目录签名并校验，确认证书真的可用。
    /// 容器内主可执行文件是宿主的，跳过测试签名。
    private func testSignCertificate() async -> String {
        if HostEnvironment.isGuestHosted {
            return "容器内运行，跳过测试签名（独立安装后可验证）。"
        }
        guard let cert = CertificateStore.load(),
              let executable = Bundle.main.executableURL else {
            return "无法做测试签名。"
        }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("MimicSignTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        do {
            try fm.copyItem(at: executable, to: temp)
        } catch {
            return "测试签名准备失败：\(error.localizedDescription)"
        }
        let signed: Bool = await withCheckedContinuation { continuation in
            MimicSigner.signFiles(
                at: [temp], identityData: cert.data, password: cert.password,
                identifier: Bundle.main.bundleIdentifier ?? "com.jonny.mimicstore",
                log: { message in SignLog.append(message) },
                completion: { success, _ in continuation.resume(returning: success) })
        }
        if signed && MimicSigner.verifyFile(at: temp) {
            SignLog.append("证书测试签名并校验通过")
            return "测试签名并校验通过，证书可用。"
        }
        SignLog.append("证书测试签名未通过校验")
        return "证书已保存，但测试签名校验未通过，请查看签名日志。"
    }

    /// 刷新来自安装工具（SideStore/AltStore）的证书：
    /// 优先走工具的证书导出回调（sidestore://certificate?callback_template=…），
    /// 检测不到安装来源时退回共享容器搜索。
    private func refreshCertificateFromInstaller() async {
        if let url = InstallerDetector.certificateRequestURL(for: installer) {
            SignLog.append("向 \(installer.rawValue) 请求证书刷新")
            let opened = await UIApplication.shared.open(url)
            if !opened {
                notice = "没能打开 \(installer.rawValue)，请确认它已安装；也可以改用手动导入 .p12。"
            }
            return
        }
        await importFromSideStore()
    }

    /// 从 SideStore 的共享容器里找 P12 证书并导入（密码读 SideStore 的组 defaults）。
    private func importFromSideStore() async {
        isWorking = true
        defer { isWorking = false }
        let fm = FileManager.default
        guard let groupID = MimicSigner.resolvedGroupID(containing: "SideStore"),
              let container = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            notice = "没找到 SideStore 的共享容器：请确认 SideStore 已安装，且 MimicStore 与它用同一签名团队安装。"
            return
        }

        // 在容器里浅层搜索 .p12/.pfx（深度不超过 4 层）。
        var candidates: [URL] = []
        if let enumerator = fm.enumerator(at: container, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                let depth = url.pathComponents.count - container.pathComponents.count
                if depth > 4 { enumerator.skipDescendants() }
                let ext = url.pathExtension.lowercased()
                if ext == "p12" || ext == "pfx" { candidates.append(url) }
            }
        }
        guard !candidates.isEmpty else {
            notice = "SideStore 容器里没找到 .p12 证书文件，请改用手动导入。"
            return
        }

        // 密码候选：SideStore 组 defaults 与标准 defaults 里的常见键，外加空密码。
        var passwords: [String] = []
        let suites = [UserDefaults(suiteName: groupID), UserDefaults.standard]
        for suite in suites {
            for key in ["certificatePassword", "LCCertificatePassword"] {
                if let value = suite?.string(forKey: key), !passwords.contains(value) {
                    passwords.append(value)
                }
            }
        }
        passwords.append("")

        for url in candidates {
            guard let data = try? Data(contentsOf: url) else { continue }
            for password in passwords {
                if (try? MimicSigner.certificateInfo(forData: data, password: password)) != nil {
                    CertificateStore.save(data: data, password: password)
                    refreshCertStatus()
                    let test = await testSignCertificate()
                    notice = "已从 SideStore 导入证书（\(url.lastPathComponent)）。\(test)"
                    return
                }
            }
        }
        notice = "在 SideStore 里找到了证书文件，但密码对不上（SideStore 保存的密码读不到），请改用手动导入并输入密码。"
    }

    private func resignAll() async {
        isWorking = true
        defer { isWorking = false }
        await store.resignAllApps()
        notice = store.needsSignIDs.isEmpty
            ? "重新签名完成，全部应用签名有效。"
            : "重新签名完成，仍有 \(store.needsSignIDs.count) 个应用待签名，详情见签名日志。"
    }
}

// MARK: - 免 JIT 模式诊断

/// 免 JIT 模式诊断页：逐项检查证书、测试签名、LiveProcess 扩展与 App Group，
/// 并显示最近一次客体启动错误。出问题时先看这里，再看签名日志。
struct JITLessDiagnoseView: View {
    @EnvironmentObject var store: MimicStoreStore

    @State private var installer: InstallerKind = .unknown
    @State private var certInfo: CertificateInfo?
    @State private var hasCert = false
    @State private var testSignState: TestSignState = .pending
    @State private var lastLaunchError: String?

    enum TestSignState {
        case pending, running, passed, failed(String), skipped
    }

    private var liveProcessPresent: Bool {
        guard let plugIns = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(
            atPath: plugIns.appendingPathComponent("LiveProcess.appex/LiveProcess").path)
    }

    private var groupID: String { CertificateStore.groupID }

    private var groupContainerOK: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil
    }

    var body: some View {
        List {
            Section("诊断结果") {
                diagnoseRow("安装来源", ok: installer != .unknown,
                            detail: installer == .unknown ? "未检测到 SideStore/AltStore" : installer.rawValue)
                diagnoseRow("签名证书", ok: hasCert,
                            detail: hasCert ? "已导入" : "未导入")
                if let certInfo {
                    if let expiry = certInfo.expiry {
                        diagnoseRow("证书有效期", ok: expiry > Date(),
                                    detail: expiry.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("证书团队", value: certInfo.team.isEmpty ? "—" : certInfo.team)
                }
                testSignRow
                diagnoseRow("LiveProcess 扩展", ok: liveProcessPresent,
                            detail: liveProcessPresent ? "已随包安装" : "缺失，客体无法启动")
                diagnoseRow("App Group", ok: groupContainerOK, detail: groupID)
                diagnoseRow("JIT 状态", ok: true, detail: "免 JIT 模式（客体无需 JIT 权限）")
            }

            Section("运行状态") {
                LabeledContent("正在运行", value: "\(store.runningIDs.count) 个应用")
                LabeledContent("待签名", value: "\(store.needsSignIDs.count) 个应用")
                if let lastLaunchError, !lastLaunchError.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最近一次启动错误").font(.subheadline).foregroundStyle(.secondary)
                        Text(lastLaunchError).font(.subheadline)
                    }
                } else {
                    LabeledContent("最近一次启动错误", value: "无")
                }
            }

            Section {
                Button {
                    Task { await runTestSign() }
                } label: {
                    Label("重新运行测试签名", systemImage: "signature")
                }
                .disabled(!hasCert)
            } footer: {
                Text("测试签名会把宿主可执行文件拷到临时目录，用当前证书签名并做库校验级验证，与客体实际签名走同一条路径。")
            }
        }
        .navigationTitle("免 JIT 模式诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
    }

    private var testSignRow: some View {
        HStack(spacing: 10) {
            switch testSignState {
            case .pending, .skipped:
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .running:
                ProgressView()
            case .passed:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("测试签名")
                Text(testSignDetail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var testSignDetail: String {
        switch testSignState {
        case .pending: return "等待运行"
        case .running: return "正在签名并校验…"
        case .passed: return "签名并校验通过，证书可用"
        case .failed(let detail): return detail
        case .skipped:
            return HostEnvironment.isGuestHosted ? "容器内运行，跳过（独立安装后可验证）" : "没有证书，跳过"
        }
    }

    private func diagnoseRow(_ title: String, ok: Bool, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() async {
        installer = InstallerDetector.detect()
        hasCert = CertificateStore.hasCertificate
        certInfo = CertificateStore.info()
        lastLaunchError = UserDefaults(suiteName: groupID)?.string(forKey: "MimicLastLaunchError")
        await runTestSign()
    }

    private func runTestSign() async {
        // 容器内主可执行文件是宿主的，测试签名无意义且有风险，直接跳过。
        if HostEnvironment.isGuestHosted {
            testSignState = .skipped
            return
        }
        guard let cert = CertificateStore.load(), let executable = Bundle.main.executableURL else {
            testSignState = .skipped
            return
        }
        testSignState = .running
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("MimicDiagnose-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        do {
            try fm.copyItem(at: executable, to: temp)
        } catch {
            testSignState = .failed("准备失败：\(error.localizedDescription)")
            return
        }
        let signed: Bool = await withCheckedContinuation { continuation in
            MimicSigner.signFiles(
                at: [temp], identityData: cert.data, password: cert.password,
                identifier: Bundle.main.bundleIdentifier ?? "com.jonny.mimicstore",
                log: { message in SignLog.append(message) },
                completion: { success, _ in continuation.resume(returning: success) })
        }
        if signed && MimicSigner.verifyFile(at: temp) {
            SignLog.append("诊断测试签名通过")
            testSignState = .passed
        } else {
            SignLog.append("诊断测试签名未通过")
            testSignState = .failed("签名或校验未通过，详情见签名日志")
        }
    }
}
