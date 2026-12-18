import SwiftUI

struct UpdatesView: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue
    @State private var showUpToDate = false

    private var layout: CatalogLayout { CatalogLayout(rawValue: layoutRaw) ?? .banner }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("更新")
                            .font(.system(size: 38, weight: .bold))
                        Spacer()
                        LayoutToggleButton()
                    }
                    .padding(.top, 6)
                    if store.updates.isEmpty {
                        EmptyStateView(symbol: "checkmark.circle", title: "已是最新", message: "容器里已安装的软件没有可用更新")
                    } else {
                        BigActionButton(title: "全部更新（\(store.updates.count)）") {
                            for entry in store.updates {
                                if let latest = entry.latest {
                                    downloads.enqueue(app: entry, version: latest)
                                }
                            }
                        }
                        if layout == .banner {
                            LazyVStack(spacing: 12) {
                                ForEach(store.updates) { entry in
                                    updateRow(entry)
                                }
                            }
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                                ForEach(store.updates) { entry in
                                    updateCell(entry)
                                }
                            }
                        }
                    }
                    if !store.upToDate.isEmpty {
                        DisclosureGroup(isExpanded: $showUpToDate) {
                            if layout == .banner {
                                LazyVStack(spacing: 10) {
                                    ForEach(store.upToDate) { entry in
                                        CatalogRow(entry: entry)
                                    }
                                }
                                .padding(.top, 8)
                            } else {
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                                    ForEach(store.upToDate) { entry in
                                        CatalogGridCell(entry: entry)
                                    }
                                }
                                .padding(.top, 8)
                            }
                        } label: {
                            Text("已是最新（\(store.upToDate.count)）")
                                .font(.headline)
                        }
                        .padding(.top, 6)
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

    private func updateRow(_ entry: CatalogApp) -> some View {
        let installed = store.installed[entry.app.bundleIdentifier]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AppIconView(iconURL: entry.app.iconURL, name: entry.app.name, tint: entry.app.tintColor ?? entry.sourceTint, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.app.name)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text("\(installed?.version ?? "?") → \(entry.latest?.version ?? "?") · \(Format.bytes(entry.latest?.size))")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                EntryActionButton(entry: entry)
            }
            if let notes = entry.latest?.localizedDescription, !notes.isEmpty {
                Text(notes)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func updateCell(_ entry: CatalogApp) -> some View {
        let installed = store.installed[entry.app.bundleIdentifier]
        return VStack(spacing: 8) {
            AppIconView(iconURL: entry.app.iconURL, name: entry.app.name, tint: entry.app.tintColor ?? entry.sourceTint, size: 64, cornerRadius: 16)
            VStack(spacing: 2) {
                Text(entry.app.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text("\(installed?.version ?? "?") → \(entry.latest?.version ?? "?")")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(Format.bytes(entry.latest?.size))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            EntryActionButton(entry: entry)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
