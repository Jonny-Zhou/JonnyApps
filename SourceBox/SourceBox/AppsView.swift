import SwiftUI

struct AppsView: View {
    @EnvironmentObject private var store: SourceStore
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue
    @State private var searchText = ""
    @State private var selectedSourceID: UUID?
    @State private var revealLimit = 240

    private var layout: CatalogLayout { CatalogLayout(rawValue: layoutRaw) ?? .banner }

    private var filtered: [CatalogApp] {
        let query = searchText.lowercased()
        return store.catalog.filter { entry in
            if let selectedSourceID, entry.sourceID != selectedSourceID { return false }
            if query.isEmpty { return true }
            return entry.searchText.contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("软件")
                            .font(.system(size: 38, weight: .bold))
                        Spacer()
                        LayoutToggleButton()
                    }
                    .padding(.top, 6)
                    searchField
                    filterChips
                    if filtered.isEmpty {
                        EmptyStateView(symbol: "square.grid.3x3", title: "没有软件", message: searchText.isEmpty ? "先在源管理里添加并刷新软件源" : "换个关键词试试")
                    } else if layout == .banner {
                        LazyVStack(spacing: 12) {
                            ForEach(filtered.prefix(revealLimit)) { entry in
                                CatalogRow(entry: entry)
                            }
                            revealSentinel
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(filtered.prefix(revealLimit)) { entry in
                                CatalogGridCell(entry: entry)
                            }
                        }
                        revealSentinel
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 110)
            }
            .navigationBarHidden(true)
            .refreshable {
                await store.refreshAll(force: true)
            }
            .onChange(of: searchText) { _, _ in revealLimit = 240 }
            .onChange(of: selectedSourceID) { _, _ in revealLimit = 240 }
        }
    }

    @ViewBuilder
    private var revealSentinel: some View {
        if filtered.count > revealLimit {
            Color.clear.frame(height: 1)
                .onAppear { revealLimit += 240 }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索软件", text: $searchText)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部", selected: selectedSourceID == nil) {
                    selectedSourceID = nil
                }
                ForEach(store.records.filter { $0.enabled }) { record in
                    chip(title: store.sourceName(for: record), selected: selectedSourceID == record.id) {
                        selectedSourceID = record.id
                    }
                }
            }
            .padding(4)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? Color.gray.opacity(0.16) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Shared install/unlock tap handling for rows and grid cells.
struct EntryActionButton: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    var entry: CatalogApp
    @State private var showUnlock = false

    var body: some View {
        StatePillButton(state: store.installState(for: entry, downloads: downloads)) {
            if entry.locked {
                showUnlock = true
            } else if let latest = entry.latest {
                downloads.enqueue(app: entry, version: latest)
            }
        }
        .sheet(isPresented: $showUnlock) {
            if let record = store.records.first(where: { $0.id == entry.sourceID }) {
                UnlockSheet(record: record)
            }
        }
    }
}

struct CatalogRow: View {
    var entry: CatalogApp
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(iconURL: entry.app.iconURL, name: entry.app.name, tint: entry.app.tintColor ?? entry.sourceTint, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.app.name)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            EntryActionButton(entry: entry)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture { showDetail = true }
        .sheet(isPresented: $showDetail) {
            AppDetailView(entry: entry)
        }
    }

    private var subtitle: String {
        guard let latest = entry.latest else { return entry.sourceName }
        return "\(latest.version) · \(Format.bytes(latest.size))"
    }
}

struct CatalogGridCell: View {
    var entry: CatalogApp
    @State private var showDetail = false

    var body: some View {
        VStack(spacing: 8) {
            AppIconView(iconURL: entry.app.iconURL, name: entry.app.name, tint: entry.app.tintColor ?? entry.sourceTint, size: 64, cornerRadius: 16)
            VStack(spacing: 2) {
                Text(entry.app.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            EntryActionButton(entry: entry)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture { showDetail = true }
        .sheet(isPresented: $showDetail) {
            AppDetailView(entry: entry)
        }
    }

    private var subtitle: String {
        guard let latest = entry.latest else { return entry.sourceName }
        return "\(latest.version) · \(Format.bytes(latest.size))"
    }
}

struct AppDetailView: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    @Environment(\.dismiss) private var dismiss
    var entry: CatalogApp

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if entry.locked {
                        lockedBanner
                    }
                    if !entry.app.screenshotURLs.isEmpty {
                        screenshots
                    }
                    if let description = entry.app.localizedDescription, !description.isEmpty {
                        section(title: "简介") {
                            Text(description)
                                .font(.body)
                        }
                    }
                    if let latest = entry.latest, let notes = latest.localizedDescription, !notes.isEmpty {
                        section(title: "更新说明") {
                            Text(notes)
                                .font(.body)
                        }
                    }
                    section(title: "版本历史") {
                        VStack(spacing: 10) {
                            ForEach(entry.app.versions) { version in
                                versionRow(version)
                            }
                        }
                    }
                    infoSection
                }
                .padding(16)
            }
            .navigationTitle(entry.app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            AppIconView(iconURL: entry.app.iconURL, name: entry.app.name, tint: entry.app.tintColor ?? entry.sourceTint, size: 84, cornerRadius: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.app.name)
                    .font(.title2.bold())
                if let developer = entry.app.developerName {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let latest = entry.latest {
                    Text("\(latest.version) · \(Format.bytes(latest.size))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            EntryActionButton(entry: entry)
        }
    }

    private var lockedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
            Text("该软件来自 UDID 自签源，绑定 UDID 解锁后才能下载。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var screenshots: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(entry.app.screenshotURLs, id: \.self) { string in
                    ScreenshotView(urlString: string)
                }
            }
        }
    }

    private func versionRow(_ version: AltVersion) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(version.version + (version.buildVersion.map { " (\($0))" } ?? ""))
                    .font(.system(size: 15, weight: .semibold))
                Text([version.parsedDate.map { SourceBoxDate.relative($0).replacingOccurrences(of: "更新于 ", with: "") },
                      Format.bytes(version.size)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if version.isDownloadable {
                Button("下载") {
                    downloads.enqueue(app: entry, version: version)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(red: 0.0, green: 0.45, blue: 0.95))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color(red: 0.88, green: 0.93, blue: 1.0), in: Capsule())
                .buttonStyle(.plain)
            } else {
                Text("需解锁")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var infoSection: some View {
        section(title: "信息") {
            VStack(spacing: 8) {
                infoRow("来源", entry.sourceName)
                if !entry.app.isStoreApp {
                    infoRow("包名", entry.app.bundleIdentifier)
                }
                if let category = entry.app.category {
                    infoRow("类别", category)
                }
                if let minOS = entry.latest?.minOSVersion {
                    infoRow("最低系统", "iOS " + minOS)
                }
                if let installed = store.installed[entry.app.bundleIdentifier] {
                    infoRow("已安装", [installed.version, installed.origin.label].compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
    }
}

struct ScreenshotView: View {
    var urlString: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.gray.opacity(0.15)
            }
        }
        .frame(width: 150, height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: urlString) {
            image = await IconCache.shared.image(for: urlString, pointSize: 150)
        }
    }
}
