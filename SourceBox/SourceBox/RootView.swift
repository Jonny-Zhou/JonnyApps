import SwiftUI

enum SourceBoxTab: Int, CaseIterable {
    case sources
    case apps
    case updates
    case downloads

    var title: String {
        switch self {
        case .sources: return "源管理"
        case .apps: return "软件"
        case .updates: return "更新"
        case .downloads: return "下载"
        }
    }

    var symbol: String {
        switch self {
        case .sources: return "books.vertical"
        case .apps: return "square.grid.3x3"
        case .updates: return "arrow.up.circle"
        case .downloads: return "icloud.and.arrow.down"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    @State private var tab: SourceBoxTab = .sources

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case .sources:
                    SourcesView()
                case .apps:
                    AppsView()
                case .updates:
                    UpdatesView()
                case .downloads:
                    DownloadsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            GlassDock(tab: $tab, updateCount: store.updates.count)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .task {
            await store.refreshAll(force: false)
        }
    }
}

struct GlassDock: View {
    @Binding var tab: SourceBoxTab
    var updateCount: Int

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(SourceBoxTab.allCases, id: \.rawValue) { item in
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            tab = item
                        }
                    } label: {
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 22, weight: .medium))
                                    .frame(width: 30, height: 26)
                                if item == .updates, updateCount > 0 {
                                    Text("\(min(updateCount, 99))")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.red, in: Capsule())
                                        .offset(x: 10, y: -6)
                                }
                            }
                            Text(item.title)
                                .font(.system(size: 11, weight: tab == item ? .semibold : .regular))
                        }
                        .foregroundStyle(tab == item ? Color(red: 0.0, green: 0.48, blue: 0.52) : Color.primary.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        tab == item ? .regular.tint(Color(red: 0.55, green: 0.85, blue: 0.88).opacity(0.35)) : .clear,
                        in: Capsule()
                    )
                }
            }
            .padding(6)
            .glassEffect(.regular, in: Capsule())
        }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
    }
}
