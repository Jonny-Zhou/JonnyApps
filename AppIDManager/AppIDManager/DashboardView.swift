import SwiftUI
import UIKit

struct DashboardView: View {
    @EnvironmentObject private var store: RegistrationStore
    @AppStorage("appIDLimit") private var limit: Int = 10
    @Binding var selection: Int

    @State private var showingAdd = false
    @State private var editing: Registration?
    @State private var simulatedExtensions = 0
    @State private var openFailedName = ""
    @State private var showingOpenFailed = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                TimelineView(.periodic(from: Date(), by: 60)) { context in
                    ScrollView {
                        VStack(spacing: 16) {
                            quickEntryCard
                            summaryCard(now: context.date)
                            simulatorCard(now: context.date)
                            timelineCard(now: context.date)
                            entriesSection(now: context.date)
                            hintCard
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .navigationTitle("App ID 管家")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showingAdd) {
                RegistrationEditorView(existing: nil)
            }
            .sheet(item: $editing) { registration in
                RegistrationEditorView(existing: registration)
            }
            .alert("未检测到该应用", isPresented: $showingOpenFailed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("没有打开 \(openFailedName)，可能未安装，或者它没有响应跳转。")
            }
        }
    }

    // MARK: - 快捷入口

    private struct QuickEntry: Identifiable {
        var name: String
        var scheme: String
        var symbol: String
        var color: Color
        var id: String { scheme }
        var url: URL? { URL(string: scheme) }
    }

    private var quickEntries: [QuickEntry] {
        [
            QuickEntry(name: "AltStore PAL", scheme: "altstore://", symbol: "storefront.fill", color: Color(red: 0.0, green: 0.72, blue: 0.65)),
            QuickEntry(name: "AltStore Classic", scheme: "altstore-classic://", symbol: "storefront.fill", color: Color(red: 0.15, green: 0.55, blue: 0.95)),
            QuickEntry(name: "SideStore", scheme: "sidestore://", symbol: "arrow.triangle.2.circlepath", color: Color(red: 0.91, green: 0.27, blue: 0.48)),
            QuickEntry(name: "LiveContainer", scheme: "livecontainer://", symbol: "shippingbox.fill", color: Color(red: 0.04, green: 0.52, blue: 1.0)),
            QuickEntry(name: "zContainer", scheme: "zcontainer://", symbol: "square.grid.3x3.fill", color: Color(red: 0.85, green: 0.15, blue: 0.55)),
        ]
    }

    private var quickEntryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("快捷入口", systemImage: "bolt.fill")
                    .font(.headline)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(quickEntries) { entry in
                        quickEntryButton(entry)
                    }
                }
            }
        }
    }

    private func quickEntryButton(_ entry: QuickEntry) -> some View {
        Button {
            openQuickEntry(entry)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: entry.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(entry.color)
                    .frame(width: 46, height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(entry.color.opacity(0.16))
                    )
                Text(entry.name)
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    // 不用 canOpenURL 预判是否安装：本应用在 LiveContainer 里运行时，
    // 宿主未声明这些 scheme 时 canOpenURL 会误报未安装。直接尝试打开，失败再提示。
    private func openQuickEntry(_ entry: QuickEntry) {
        guard let url = entry.url else { return }
        UIApplication.shared.open(url, options: [:]) { success in
            if !success {
                DispatchQueue.main.async {
                    openFailedName = entry.name
                    showingOpenFailed = true
                }
            }
        }
    }

    // MARK: - 总览

    private func summaryCard(now: Date) -> some View {
        let used = store.usedSlots(at: now)
        let remaining = max(0, limit - used)
        let next = store.freeingEvents(at: now).first
        return GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.10), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: limit > 0 ? min(1, Double(used) / Double(limit)) : 0)
                            .stroke(Theme.accentGradient, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text("\(used)")
                                .font(.title.weight(.bold))
                            Text("/ \(limit)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 86, height: 86)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("已用 \(used) 个，还剩 \(remaining) 个")
                            .font(.headline)
                        if let next {
                            Text("下次释放：\(Format.dateTime(next.date))（\(next.slots) 个）")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("当前没有生效中的注册")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if remaining == 0 {
                            Badge(text: "已满，等到期释放", color: .orange)
                        }
                    }
                    Spacer()
                }
                UsageBar(fraction: limit > 0 ? Double(used) / Double(limit) : 0)
            }
        }
    }

    // MARK: - 模拟注册

    private func simulatorCard(now: Date) -> some View {
        let cost = 1 + simulatedExtensions
        let result = store.simulate(cost: cost, limit: limit, at: now)
        return GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("模拟注册", systemImage: "wand.and.stars")
                        .font(.headline)
                    Spacer()
                    Badge(text: "占 \(cost) 个", color: .purple)
                }
                Stepper("扩展数量：\(simulatedExtensions)", value: $simulatedExtensions, in: 0...12)
                if cost > limit {
                    Text("这个应用本身就超过上限 \(limit) 个，免费账号装不了。")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else if result.fitsNow {
                    Text("现在就能注册，注册后还剩 \(limit - store.usedSlots(at: now) - cost) 个。")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else if let earliest = result.earliest {
                    Text("现在装不下，等到 \(Format.dateTime(earliest)) 释放后可以。")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: - 释放时间线

    private func timelineCard(now: Date) -> some View {
        let events = store.freeingEvents(at: now)
        return GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("释放时间线", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                if events.isEmpty {
                    Text("暂无待释放的 App ID。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(events) { event in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Format.dateTime(event.date))
                                    .font(.subheadline.weight(.semibold))
                                Text(event.names.joined(separator: "、"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Badge(text: "释放 \(event.slots) 个", color: .green)
                        }
                        if event.date != events.last?.date {
                            Divider().overlay(Color.white.opacity(0.08))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 记录列表

    private func entriesSection(now: Date) -> some View {
        let active = store.activeRegistrations(at: now)
        let expired = store.expiredRegistrations(at: now)
        return VStack(alignment: .leading, spacing: 12) {
            if store.registrations.isEmpty {
                GlassCard {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("还没有注册记录")
                            .font(.headline)
                        Text("签名安装应用后，把它记进来，这里会帮你算 App ID 什么时候空出来。也可以去「体检」页解析 IPA 后一键记入。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button("手动添加") { showingAdd = true }
                                .buttonStyle(.borderedProminent)
                            Button("去体检 IPA") { selection = 1 }
                                .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            if !active.isEmpty {
                Text("生效中（\(active.count)）")
                    .font(.headline)
                    .padding(.horizontal, 4)
                ForEach(active) { registration in
                    entryCard(registration, now: now)
                }
            }

            if !expired.isEmpty {
                Text("已释放（\(expired.count)）")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                ForEach(expired) { registration in
                    entryCard(registration, now: now)
                        .opacity(0.55)
                }
            }
        }
    }

    private func entryCard(_ registration: Registration, now: Date) -> some View {
        let active = registration.isActive(at: now)
        let expiringSoon = active && registration.expiresAt.timeIntervalSince(now) < 24 * 3600
        return GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(registration.appName)
                            .font(.headline)
                        Text(registration.bundleID)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Badge(text: "占 \(registration.cost) 个", color: active ? .blue : .gray)
                    if expiringSoon {
                        Badge(text: "即将释放", color: .green)
                    }
                }
                UsageBar(fraction: registration.consumedFraction(at: now))
                HStack {
                    Text("注册 \(Format.dateTime(registration.registeredAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(active ? Format.countdown(to: registration.expiresAt, now: now) : "已释放")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                }
                if !registration.note.isEmpty {
                    Text(registration.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { editing = registration }
        .contextMenu {
            Button {
                editing = registration
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.delete(registration)
            } label: {
                Label("删除记录", systemImage: "trash")
            }
        }
    }

    private var hintCard: some View {
        GlassCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                Text("删应用不会释放 App ID。App ID 在注册 7 天后到期才空出来；删掉应用只释放「同时安装 3 个」的名额，不影响 App ID 计数。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
