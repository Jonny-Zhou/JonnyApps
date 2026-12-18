import SwiftUI

struct AppsView: View {
    @EnvironmentObject private var store: SourceStore
    @State private var searchText = ""
    @State private var selectedSourceID: UUID?

    private var filtered: [CatalogApp] {
        store.catalog.filter { entry in
            if let selectedSourceID, entry.sourceID != selectedSourceID { return false }
            if searchText.isEmpty { return true }
            let query = searchText.lowercased()
            return entry.app.name.lowercased().contains(query)
                || entry.app.bundleIdentifier.lowercased().contains(query)
                || (entry.app.developerName ?? "").lowercased().contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("软件")
                        .font(.system(size: 38, weight: .bold))
                        .padding(.top, 6)
                    searchField
                    filterChips
                    if filtered.isEmpty {
                        EmptyStateView(symbol: "square.grid.3x3", title: "没有软件", message: searchText.isEmpty ? "先在源管理里添加并刷新软件源" : "换个关键词试试")
                    }
                    ForEach(filtered) { entry in
                        CatalogRow(entry: entry)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 110)
            }
            .navigationBarHidden(true)
            .refreshable {
                await store.refreshAll(force: true)
            }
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

struct CatalogRow: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    var entry: CatalogApp
    @State private var showDetail = false

    var body: some View {
        let state = store.installState(for: entry, downloads: downloads)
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
            StatePillButton(state: state) {
                if let latest = entry.latest {
                    downloads.enqueue(app: entry, version: latest)
                }
            }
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
        let state = store.installState(for: entry, downloads: downloads)
        return HStack(spacing: 14) {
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
            StatePillButton(state: state) {
                if let latest = entry.latest {
                    downloads.enqueue(app: entry, version: latest)
                }
            }
        }
    }

    private var screenshots: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(entry.app.screenshotURLs, id: \.self) { string in
                    if let url = URL(string: string) {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                Color.gray.opacity(0.15)
                            }
                        }
                        .frame(width: 150, height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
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
            Button("下载") {
                downloads.enqueue(app: entry, version: version)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color(red: 0.0, green: 0.45, blue: 0.95))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(red: 0.88, green: 0.93, blue: 1.0), in: Capsule())
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var infoSection: some View {
        section(title: "信息") {
            VStack(spacing: 8) {
                infoRow("来源", entry.sourceName)
                infoRow("包名", entry.app.bundleIdentifier)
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
