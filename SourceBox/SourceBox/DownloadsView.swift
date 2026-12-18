import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject private var store: SourceStore
    @EnvironmentObject private var downloads: DownloadEngine
    @AppStorage("sourcebox.layoutMode") private var layoutRaw: String = CatalogLayout.banner.rawValue
    @State private var shareJob: DownloadJob?

    private var layout: CatalogLayout { CatalogLayout(rawValue: layoutRaw) ?? .banner }

    private var active: [DownloadJob] {
        downloads.jobs.filter { $0.state == .downloading || $0.state == .queued || $0.state == .paused }
    }

    private var failed: [DownloadJob] {
        downloads.jobs.filter { $0.state == .failed }
    }

    private var completed: [DownloadJob] {
        downloads.jobs.filter { $0.state == .completed }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("下载")
                            .font(.system(size: 38, weight: .bold))
                        Spacer()
                        if !completed.isEmpty {
                            Button("清除已完成") {
                                downloads.clearFinished()
                            }
                            .font(.subheadline)
                        }
                        LayoutToggleButton()
                    }
                    .padding(.top, 6)

                    if downloads.jobs.isEmpty {
                        EmptyStateView(symbol: "icloud.and.arrow.down", title: "暂无下载", message: "在软件页点安装，下载会显示在这里")
                    }

                    if layout == .banner {
                        if !active.isEmpty {
                            sectionTitle("进行中")
                            LazyVStack(spacing: 12) {
                                ForEach(active) { job in activeRow(job) }
                            }
                        }
                        if !failed.isEmpty {
                            sectionTitle("失败")
                            LazyVStack(spacing: 12) {
                                ForEach(failed) { job in failedRow(job) }
                            }
                        }
                        if !completed.isEmpty {
                            sectionTitle("已完成")
                            LazyVStack(spacing: 12) {
                                ForEach(completed) { job in completedRow(job) }
                            }
                        }
                    } else {
                        if !active.isEmpty {
                            sectionTitle("进行中")
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                                ForEach(active) { job in activeCell(job) }
                            }
                        }
                        if !failed.isEmpty {
                            sectionTitle("失败")
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                                ForEach(failed) { job in failedCell(job) }
                            }
                        }
                        if !completed.isEmpty {
                            sectionTitle("已完成")
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                                ForEach(completed) { job in completedCell(job) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 110)
            }
            .navigationBarHidden(true)
            .sheet(item: $shareJob) { job in
                ShareSheet(items: [downloads.finalFileURL(job)])
            }
        }
    }

    /// Liquid capsule progress: fill sweeps with progress, % + speed inside.
    private func progressCapsule(_ progress: Double, speed: Double = 0, height: CGFloat = 22) -> some View {
        let clamped = min(max(progress, 0), 1)
        let speedText = Format.speed(speed)
        return ZStack {
            Capsule().fill(Color.gray.opacity(0.16))
            GeometryReader { geo in
                Capsule()
                    .fill(Color(red: 0.0, green: 0.48, blue: 0.52))
                    .frame(width: max(height, geo.size.width * clamped))
                    .animation(.easeInOut(duration: 0.3), value: clamped)
            }
            .clipShape(Capsule())
            Text(speedText.isEmpty ? "\(Int(clamped * 100))%" : "\(Int(clamped * 100))% · \(speedText)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(clamped > 0.4 ? Color.white : Color(red: 0.0, green: 0.48, blue: 0.52))
                .lineLimit(1)
        }
        .frame(height: height)
    }

    /// Labeled download controls: pause keeps resume state, cancel cleans up.
    private func downloadControls(_ job: DownloadJob) -> some View {
        HStack(spacing: 10) {
            if job.state == .downloading {
                smallButton("暂停") { downloads.pause(job) }
            } else if job.state == .paused || job.state == .queued {
                smallButton(job.state == .paused ? "继续" : "暂停") {
                    if job.state == .paused { downloads.resume(job) } else { downloads.pause(job) }
                }
            }
            Button("取消") { downloads.cancel(job) }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.10), in: Capsule())
                .buttonStyle(.plain)
        }
    }

    private func activeCell(_ job: DownloadJob) -> some View {
        let progress = downloads.progress[job.id] ?? 0
        return VStack(spacing: 8) {
            Text(job.appName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            Text("\(Format.bytes(downloads.downloadedBytes(job))) / \(Format.bytes(job.totalBytes > 0 ? job.totalBytes : nil))")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            progressCapsule(progress, speed: downloads.speeds[job.id] ?? 0)
            downloadControls(job)
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func failedCell(_ job: DownloadJob) -> some View {
        VStack(spacing: 8) {
            Text(job.appName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            Text(job.errorMessage ?? "下载失败")
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                smallButton("重试") { downloads.resume(job) }
                iconButton("trash") { downloads.cancel(job) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func completedCell(_ job: DownloadJob) -> some View {
        VStack(spacing: 8) {
            Text(job.appName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            Text("\(job.version) · \(Format.bytes(job.totalBytes))")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            dispatchBadge(job)
            if let message = job.dispatchMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(job.dispatchState == .failed ? .red : .secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                if job.dispatchState != .succeeded {
                    smallButton("发送安装") {
                        Task { await DispatchCoordinator.shared.dispatch(job: job, store: store, downloads: downloads) }
                    }
                }
                smallButton("分享") { shareJob = job }
                iconButton("trash") { downloads.deleteCompleted(job) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .padding(.top, 6)
    }

    private func activeRow(_ job: DownloadJob) -> some View {
        let progress = downloads.progress[job.id] ?? 0
        let written = downloads.downloadedBytes(job)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.appName)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text("\(Format.bytes(written)) / \(Format.bytes(job.totalBytes > 0 ? job.totalBytes : nil))\(speedText(job))")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                downloadControls(job)
            }
            progressCapsule(progress, speed: downloads.speeds[job.id] ?? 0, height: 24)
            if job.state == .queued {
                Text("等待中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if job.state == .paused {
                Text("已暂停")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func failedRow(_ job: DownloadJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.appName)
                        .font(.system(size: 16, weight: .semibold))
                    Text(job.errorMessage ?? "下载失败")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                Button("重试") { downloads.resume(job) }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.0, green: 0.45, blue: 0.95))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.88, green: 0.93, blue: 1.0), in: Capsule())
                    .buttonStyle(.plain)
                iconButton("trash") { downloads.cancel(job) }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func completedRow(_ job: DownloadJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.appName)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text("\(job.version) · \(Format.bytes(job.totalBytes))")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                dispatchBadge(job)
            }
            if let message = job.dispatchMessage {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(job.dispatchState == .failed ? .red : .secondary)
            }
            HStack(spacing: 10) {
                if job.dispatchState != .succeeded {
                    smallButton("发送安装") {
                        Task { await DispatchCoordinator.shared.dispatch(job: job, store: store, downloads: downloads) }
                    }
                }
                smallButton("分享") {
                    shareJob = job
                }
                Spacer()
                iconButton("trash") { downloads.deleteCompleted(job) }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func dispatchBadge(_ job: DownloadJob) -> some View {
        let (text, color): (String, Color) = {
            switch job.dispatchState {
            case .succeeded: return ("已安装", .green)
            case .waitingResult: return ("等待确认", .orange)
            case .dispatching: return ("发送中", .orange)
            case .failed: return ("发送失败", .red)
            case .notDispatched: return ("待发送", .secondary)
            }
        }()
        return Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.13), in: Capsule())
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(red: 0.0, green: 0.45, blue: 0.95))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color(red: 0.88, green: 0.93, blue: 1.0), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func speedText(_ job: DownloadJob) -> String {
        let speed = Format.speed(downloads.speeds[job.id] ?? 0)
        return speed.isEmpty ? "" : " · " + speed
    }
}

/// Coordinates post-download dispatch and Zeus result tracking.
@MainActor
final class DispatchCoordinator {
    static let shared = DispatchCoordinator()
    private var pollingTask: Task<Void, Never>?
    /// Auto-retry budget when the target guest is still running: the Zeus
    /// request carries terminateRunning, and we re-dispatch while the host
    /// quits the guest.
    private var runningRetries: [UUID: Int] = [:]
    private let maxRunningRetries = 3

    func dispatch(job: DownloadJob, store: SourceStore, downloads: DownloadEngine) async {
        runningRetries[job.id] = 0
        await dispatchOnce(job: job, store: store, downloads: downloads)
    }

    private func dispatchOnce(job: DownloadJob, store: SourceStore, downloads: DownloadEngine) async {
        guard let entry = store.catalog.flatMap({ $0.groupMembers }).first(where: { $0.app.bundleIdentifier == job.bundleIdentifier }),
              let version = entry.app.versions.first(where: { $0.version == job.version }) ?? entry.latest else {
            downloads.updateDispatch(job.id, state: .failed, message: "找不到对应软件信息，请刷新源后重试")
            return
        }
        downloads.updateDispatch(job.id, state: .dispatching, message: "正在发送到容器…")
        let outcome = await ContainerBridge.shared.dispatch(
            fileURL: downloads.finalFileURL(job),
            app: entry,
            version: version,
            installed: store.installed[job.bundleIdentifier]
        )
        switch outcome {
        case .sentToZeus(let requestID):
            downloads.updateDispatch(job.id, state: .waitingResult, message: outcome.message, zeusRequestID: requestID)
            startPolling(store: store, downloads: downloads)
        case .openedDeepLink(let container):
            downloads.updateDispatch(job.id, state: .succeeded, message: outcome.message)
            store.recordDispatch(bundleID: job.bundleIdentifier, version: job.version, build: job.build, container: container.displayName, succeeded: true)
        case .shared:
            downloads.updateDispatch(job.id, state: .succeeded, message: outcome.message)
        case .failed(let message):
            downloads.updateDispatch(job.id, state: .failed, message: message)
        }
    }

    private func indicatesRunning(_ result: ZeusResultPayload) -> Bool {
        let outcome = result.outcome.lowercased()
        if outcome.contains("running") { return true }
        let message = result.message ?? ""
        return message.contains("正在运行") || message.lowercased().contains("is running")
    }

    func checkPendingResults(store: SourceStore, downloads: DownloadEngine) {
        var anyPending = false
        for job in downloads.jobs where job.dispatchState == .waitingResult {
            guard let requestID = job.zeusRequestID else { continue }
            if let result = ContainerBridge.shared.zeusResult(requestID: requestID) {
                if result.succeeded {
                    runningRetries[job.id] = nil
                    downloads.updateDispatch(job.id, state: .succeeded, message: "zContainer 已安装 \(result.version ?? job.version)")
                    store.recordDispatch(
                        bundleID: job.bundleIdentifier,
                        version: result.version ?? job.version,
                        build: result.build ?? job.build,
                        container: "zContainer",
                        succeeded: true
                    )
                } else if indicatesRunning(result) {
                    let attempt = (runningRetries[job.id] ?? 0) + 1
                    if attempt <= maxRunningRetries {
                        runningRetries[job.id] = attempt
                        downloads.updateDispatch(job.id, state: .dispatching, message: "应用正在运行，正在关闭后自动重试（\(attempt)/\(maxRunningRetries)）…")
                        let retryJob = job
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(4))
                            await self.dispatchOnce(job: retryJob, store: store, downloads: downloads)
                        }
                    } else {
                        runningRetries[job.id] = nil
                        downloads.updateDispatch(job.id, state: .failed, message: "应用仍在运行且未能自动关闭，请在 zContainer 里关闭它后点发送安装")
                    }
                } else {
                    runningRetries[job.id] = nil
                    downloads.updateDispatch(job.id, state: .failed, message: result.message ?? "zContainer 未完成安装（\(result.outcome)）")
                }
            } else {
                anyPending = true
            }
        }
        if anyPending {
            startPolling(store: store, downloads: downloads)
        }
    }

    private func startPolling(store: SourceStore, downloads: DownloadEngine) {
        guard pollingTask == nil else { return }
        pollingTask = Task { @MainActor in
            defer { pollingTask = nil }
            // Fast polls first so 已安装 flips within ~2s of host
            // confirmation, then relax.
            for iteration in 0..<140 {
                try? await Task.sleep(for: .seconds(iteration < 20 ? 1.5 : 5))
                if Task.isCancelled { return }
                let pending = downloads.jobs.contains { $0.dispatchState == .waitingResult }
                if !pending { return }
                checkPendingResults(store: store, downloads: downloads)
            }
            for job in downloads.jobs where job.dispatchState == .waitingResult {
                downloads.updateDispatch(job.id, state: .failed, message: "等待 zContainer 结果超时，可点发送安装重试")
            }
        }
    }
}
