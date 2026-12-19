import SwiftUI

struct UpdatesView: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    /// Dock re-tap counter: scrolls this page to top (no nav stack
    /// to pop on this tab).
    var retapCount: Int = 0
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue
    @State private var showUpToDate = false

    private var layout: CatalogLayout { CatalogLayout(rawValue: layoutRaw) ?? .banner }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TabTopAnchor()
                    PageHeader(title: "更新") {
                        LayoutToggleButton()
                    }
                    if !store.refreshing.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在检查更新…")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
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
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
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
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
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
                    if !store.ignoredUpdates.isEmpty {
                        DisclosureGroup {
                            LazyVStack(spacing: 10) {
                                ForEach(store.ignoredUpdates) { entry in
                                    ignoredRow(entry)
                                }
                            }
                            .padding(.top, 8)
                        } label: {
                            Text("已忽略（\(store.ignoredUpdates.count)）")
                                .font(.headline)
                        }
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 78)
            }
            .navigationBarHidden(true)
            .refreshable {
                await store.refreshAll(force: true)
            }
            .tabRetapScroll(retapCount: retapCount)
        }
    }

    private func ignoredRow(_ entry: CatalogApp) -> some View {
        let best = entry.bestEntry
        let reason = store.isIgnored(entry)
            ? "已忽略此应用"
            : "已跳过 \(store.skippedVersion(entry) ?? best.latest?.version ?? "")"
        return HStack(spacing: 12) {
            AppIconView(iconURL: best.app.iconURL, name: best.app.name, tint: best.app.tintColor ?? best.sourceTint, size: 44, cornerRadius: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.app.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("恢复") {
                store.unignoreApp(entry)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color(red: 0.0, green: 0.45, blue: 0.95))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(red: 0.88, green: 0.93, blue: 1.0), in: Capsule())
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func ignoreMenu(_ entry: CatalogApp) -> some View {
        Menu {
            Button {
                store.skipVersion(entry)
            } label: {
                Label("跳过此版本", systemImage: "forward.end")
            }
            Button(role: .destructive) {
                store.ignoreApp(entry)
            } label: {
                Label("忽略此应用", systemImage: "bell.slash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func updateRow(_ entry: CatalogApp) -> some View {
        let installed = store.installedApp(for: entry)
        let best = entry.bestEntry
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AppIconView(iconURL: best.app.iconURL, name: best.app.name, tint: best.app.tintColor ?? best.sourceTint, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.app.name)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text("\(installed?.version ?? "?") → \(best.latest?.version ?? "?") · \(Format.bytes(best.latest?.size))")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                EntryActionButton(entry: entry)
                ignoreMenu(entry)
            }
            if let message = store.installState(for: entry, downloads: downloads).failureMessage {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            if let notes = best.latest?.localizedDescription, !notes.isEmpty {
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
        let installed = store.installedApp(for: entry)
        let best = entry.bestEntry
        return VStack(spacing: 6) {
            AppIconView(iconURL: best.app.iconURL, name: best.app.name, tint: best.app.tintColor ?? best.sourceTint, size: 48, cornerRadius: 12)
            VStack(spacing: 1) {
                Text(entry.app.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text("\(installed?.version ?? "?") → \(best.latest?.version ?? "?")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(Format.bytes(best.latest?.size))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let message = store.installState(for: entry, downloads: downloads).failureMessage {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            HStack(spacing: 8) {
                EntryActionButton(entry: entry)
                ignoreMenu(entry)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
