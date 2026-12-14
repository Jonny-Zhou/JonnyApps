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
import UniformTypeIdentifiers

// MARK: - 源管理

struct SourcesView: View {
    @EnvironmentObject var store: MimicStoreStore
    @State private var newSourceURL = ""
    @State private var showAdd = false
    @State private var selectedSource: SubscribedSource?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.sources) { source in
                        Button { selectedSource = source } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.name.isEmpty ? "未命名源" : source.name).font(.headline)
                                Text(source.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        offsets.map { store.sources[$0] }.forEach { store.removeSource($0) }
                    }
                } header: {
                    Text("已订阅 \(store.sources.count) 个源")
                } footer: {
                    Text("支持 AltStore 格式软件源。从源安装的应用会进入「应用」列表。")
                }
            }
            .navigationTitle("源管理")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .alert("添加源", isPresented: $showAdd) {
                TextField("源地址（apps.json 的 URL）", text: $newSourceURL)
                    .keyboardType(.URL).autocorrectionDisabled()
                Button("添加") {
                    store.addSource(urlString: newSourceURL)
                    newSourceURL = ""
                }
                Button("取消", role: .cancel) { newSourceURL = "" }
            }
            .sheet(item: $selectedSource) { source in
                SourceAppsView(source: source)
            }
        }
    }
}

struct SourceAppsView: View {
    @EnvironmentObject var store: MimicStoreStore
    @Environment(\.dismiss) var dismiss
    let source: SubscribedSource

    @State private var fetched: AltSource?
    @State private var errorText: String?
    @State private var installingID: String?
    @State private var searchText = ""

    var filteredApps: [AltSourceApp] {
        guard let apps = fetched?.apps else { return [] }
        if searchText.isEmpty { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let errorText {
                    ContentUnavailableView("源加载失败", systemImage: "exclamationmark.triangle",
                                           description: Text(errorText))
                } else if fetched == nil {
                    ProgressView("正在加载源…")
                } else if filteredApps.isEmpty {
                    ContentUnavailableView("没有应用", systemImage: "magnifyingglass")
                } else {
                    List(filteredApps) { app in
                        HStack(spacing: 12) {
                            AsyncImage(url: app.iconURL.flatMap { URL(string: $0) }) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                Image(systemName: "app.fill").foregroundStyle(.secondary)
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 11))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).font(.headline)
                                Text(app.subtitle ?? app.latestVersion?.version ?? "")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if installingID == app.id {
                                ProgressView()
                            } else if store.apps.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) {
                                Text("已安装").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button("获取") { Task { await install(app) } }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                            }
                        }
                    }
                    .searchable(text: $searchText, prompt: "搜索应用")
                }
            }
            .navigationTitle(fetched?.name ?? source.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            fetched = try await store.fetchSource(source)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func install(_ app: AltSourceApp) async {
        installingID = app.id
        defer { installingID = nil }
        do {
            _ = try await store.downloadAndInstall(sourceApp: app, sourceName: fetched?.name ?? source.name)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 设置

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
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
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
                    Text("应用包与数据在「文件」App 的 MimicStore/Apps 文件夹下，可直接查看与备份。全局模块放在 MimicStore/Tweaks，单个应用的模块放在其 Apps/<编号>/Tweaks 里。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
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
