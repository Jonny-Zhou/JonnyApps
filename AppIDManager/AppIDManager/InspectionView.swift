import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct InspectionView : View {
    @EnvironmentObject private var store : RegistrationStore
    @Binding var selection : Int

    @State private var showingImporter = false
    @State private var inspection : IPAInspection?
    @State private var errorMessage : String?
    @State private var isWorking = false
    @State private var recorded = false
    @State private var copied = false
    @State private var shareItem : ShareFileItem?
    @State private var exportItem : ExportFileItem?
    @State private var lastExportURL : URL?
    @State private var exportErrorMessage : String?
    @State private var isExporting = false
    @State private var sourceBookmark : Data?
    @State private var sourceURL : URL?

    var body : some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing : 16) {
                        if let inspection {
                            resultView(inspection)
                        } else {
                            emptyView
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                if isWorking {
                    VStack(spacing : 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("正在解析 IPA…")
                            .font(.subheadline)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in : RoundedRectangle(cornerRadius : 20, style : .continuous))
                }
                if isExporting {
                    VStack(spacing : 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("正在准备另存为…")
                            .font(.subheadline)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in : RoundedRectangle(cornerRadius : 20, style : .continuous))
                }
            }
            .navigationTitle("IPA 体检")
            .fileImporter(
                isPresented : $showingImporter,
                allowedContentTypes : [UTType(filenameExtension : "ipa") ?? .data],
                allowsMultipleSelection : false
            ) { result in
                switch result {
                case .success(let urls) :
                    if let url = urls.first {
                        inspect(url)
                    }
                case .failure(let error) :
                    errorMessage = error.localizedDescription
                }
            }
            .alert("体检失败", isPresented : Binding(
                get : { errorMessage != nil },
                set : { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role : .cancel) {}
            } message : {
                Text(errorMessage ?? "")
            }
            .alert("另存为失败", isPresented : Binding(
                get : { exportErrorMessage != nil },
                set : { if !$0 { exportErrorMessage = nil } }
            )) {
                Button("好", role : .cancel) {}
            } message : {
                Text(exportErrorMessage ?? "")
            }
            .sheet(item : $shareItem) { item in
                ShareSheet(items : [item.url])
            }
            .sheet(item : $exportItem, onDismiss : {
                if let url = lastExportURL {
                    try? FileManager.default.removeItem(at : url)
                    lastExportURL = nil
                }
            }) { item in
                DocumentExportPicker(url : item.url) {
                    exportItem = nil
                }
            }
        }
    }

    private var emptyView : some View {
        GlassCard {
            VStack(spacing : 14) {
                Image(systemName : "doc.zipper")
                    .font(.system(size : 44))
                    .foregroundStyle(Theme.accentGradient)
                Text("选一个 IPA，先体检再决定装不装")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("本地解析，不上传、不联网。会读出基本信息、扩展与 App ID 成本、签名与 entitlements、隐私权限、二进制架构与文件构成。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    showingImporter = true
                } label : {
                    Label("选择 IPA 文件", systemImage : "folder")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth : .infinity)
            .padding(.vertical, 12)
        }
    }

    private func resultView(_ result : IPAInspection) -> some View {
        VStack(spacing : 16) {
            headerCard(result)
            topActions(result)
            basicCard(result)
            extensionCard(result)
            signingCard(result)
            privacyCard(result)
            binaryCard(result)
            fileCard(result)
            bottomActions(result)
        }
    }

    private func headerCard(_ result : IPAInspection) -> some View {
        GlassCard {
            HStack(spacing : 12) {
                if let iconData = result.iconData, let image = UIImage(data : iconData) {
                    Image(uiImage : image)
                        .resizable()
                        .scaledToFill()
                        .frame(width : 64, height : 64)
                        .clipShape(RoundedRectangle(cornerRadius : 14, style : .continuous))
                        .contextMenu {
                            Button {
                                shareItem = makeShareItem(data : iconData, name : "\(result.bundleID)-icon.png")
                            } label : {
                                Label("保存图标", systemImage : "square.and.arrow.down")
                            }
                        }
                }
                VStack(alignment : .leading, spacing : 2) {
                    Text(result.appName)
                        .font(.title3.weight(.bold))
                    Text(result.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let pixelSize = result.iconPixelSize {
                        Text("图标 \(pixelSize) · 长按图标可保存")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else if let note = result.iconNote {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                VStack(alignment : .trailing, spacing : 2) {
                    Text("占 \(result.appIDCost) 个")
                        .font(.headline)
                        .foregroundStyle(.purple)
                    Text("App ID")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func topActions(_ result : IPAInspection) -> some View {
        VStack(spacing : 8) {
            HStack(spacing : 10) {
                if let iconData = result.iconData {
                    Button {
                        shareItem = makeShareItem(data : iconData, name : "\(result.bundleID)-icon.png")
                    } label : {
                        Label("保存图标", systemImage : "square.and.arrow.down")
                            .frame(maxWidth : .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    exportRenamed(result)
                } label : {
                    Label("另存为", systemImage : "doc.badge.plus")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isExporting)
                Button {
                    UIPasteboard.general.string = result.summaryText
                    copied = true
                } label : {
                    Label(copied ? "已复制" : "复制摘要", systemImage : copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.bordered)
            }
            Text("另存为将保存为：\(suggestedExportName(result))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth : .infinity, alignment : .leading)
        }
    }

    private func basicCard(_ result : IPAInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("基本信息", systemImage : "info.circle")
                    .font(.headline)
                detailRow(label : "显示名", value : result.displayName)
                if let bundleName = result.bundleName {
                    detailRow(label : "Bundle 名称", value : bundleName)
                }
                detailRow(label : "Bundle ID", value : result.bundleID)
                InfoRow(label : "版本", value : "\(result.version) (\(result.build))")
                if let minOS = result.minOS {
                    InfoRow(label : "最低系统", value : "iOS \(minOS)")
                }
                if let sdkName = result.sdkName {
                    InfoRow(label : "构建 SDK", value : sdkName)
                }
                if let platformVersion = result.platformVersion {
                    InfoRow(label : "平台版本", value : platformVersion)
                }
                if !result.deviceFamilies.isEmpty {
                    InfoRow(label : "设备支持", value : result.deviceFamilies.joined(separator : "、"))
                }
                if !result.orientations.isEmpty {
                    InfoRow(label : "方向", value : result.orientations.joined(separator : "、"))
                }
                if !result.ipadOrientations.isEmpty, result.ipadOrientations != result.orientations {
                    InfoRow(label : "iPad 方向", value : result.ipadOrientations.joined(separator : "、"))
                }
                if let category = result.category {
                    detailRow(label : "应用分类", value : category)
                    if let raw = result.categoryRaw, raw != category {
                        Text(raw)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                InfoRow(label : "IPA 大小", value : Format.fileSize(result.fileSize))
                InfoRow(label : ".app 大小", value : Format.fileSize(result.appSize))
                InfoRow(label : "原文件", value : result.fileName)
            }
        }
    }

    private func extensionCard(_ result : IPAInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("扩展与 App ID 成本", systemImage : "puzzlepiece.extension")
                    .font(.headline)
                HStack(alignment : .firstTextBaseline) {
                    VStack(alignment : .leading, spacing : 2) {
                        Text("主 App")
                            .font(.subheadline.weight(.semibold))
                        Text(result.bundleID)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Badge(text : "1", color : .purple)
                }
                if result.extensions.isEmpty {
                    Text("没有扩展，只占主 App 的 1 个 App ID。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(result.extensions) { ext in
                        Divider().overlay(Color.white.opacity(0.08))
                        VStack(alignment : .leading, spacing : 3) {
                            HStack {
                                Text(ext.name)
                                    .font(.subheadline.weight(.semibold))
                                Badge(text : ext.extensionType, color : .blue)
                                Spacer()
                                Badge(text : "+1", color : .purple)
                            }
                            Text(ext.bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            HStack(spacing : 8) {
                                if let point = ext.extensionPoint {
                                    Text(point)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Text(Format.fileSize(ext.size))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                Divider().overlay(Color.white.opacity(0.08))
                InfoRow(label : "总成本", value : "1 + \(result.extensions.count) = \(result.appIDCost) 个 App ID")
            }
        }
    }

    private func signingCard(_ result : IPAInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("签名与描述文件", systemImage : "signature")
                    .font(.headline)
                if result.profileName == nil, result.teamName == nil, result.certificateExpiry == nil,
                   result.applicationIdentifier == nil, result.getTaskAllow == nil {
                    Text("IPA 里没有描述文件（未签名包），签名时将使用你的账号重新签。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    if let teamName = result.teamName {
                        InfoRow(label : "团队", value : teamIDText(result, teamName : teamName))
                    } else if let teamID = result.teamID {
                        InfoRow(label : "Team ID", value : teamID)
                    }
                    if let profileName = result.profileName {
                        detailRow(label : "描述文件", value : profileName)
                    }
                    if let created = result.profileCreationDate {
                        InfoRow(label : "描述文件创建", value : Format.date(created))
                    }
                    if let certExpiry = result.certificateExpiry {
                        expiryRow(label : "证书到期", date : certExpiry)
                    } else if result.profileName != nil {
                        InfoRow(label : "证书到期", value : "未能读取")
                    }
                    if let expiry = result.profileExpiry {
                        expiryRow(label : "描述文件到期", date : expiry)
                    }
                    if result.provisionsAllDevices {
                        InfoRow(label : "设备范围", value : "全部设备（企业分发）")
                    } else if let count = result.provisionedDeviceCount {
                        InfoRow(label : "已登记设备", value : "\(count) 台")
                    }
                    if let getTaskAllow = result.getTaskAllow {
                        warningRow(label : "可调试 (get-task-allow)", warning : getTaskAllow, value : getTaskAllow ? "是 ⚠️" : "否")
                    }
                    if let appID = result.applicationIdentifier {
                        detailRow(label : "Application Identifier", value : appID)
                    }
                    if let push = result.pushEnvironment {
                        InfoRow(label : "推送环境", value : push == "production" ? "生产（production）" : push == "development" ? "开发（development）" : push)
                    }
                    stringList(title : "App Groups", values : result.appGroups)
                    stringList(title : "Associated Domains", values : result.associatedDomains)
                    stringList(title : "Keychain Access Groups", values : result.keychainAccessGroups)
                    stringList(title : "iCloud 容器", values : result.iCloudContainers)
                }
            }
        }
    }

    private func privacyCard(_ result : IPAInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("隐私与权限", systemImage : "lock.shield")
                    .font(.headline)
                if result.privacyUsages.isEmpty {
                    Text("Info.plist 未声明隐私用途说明。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("隐私用途说明（\(result.privacyUsages.count)）")
                        .font(.subheadline.weight(.semibold))
                    ForEach(result.privacyUsages) { usage in
                        VStack(alignment : .leading, spacing : 2) {
                            HStack {
                                Text(usage.name)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(usage.key)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            if !usage.detail.isEmpty {
                                Text(usage.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                        if usage.id != result.privacyUsages.last?.id {
                            Divider().overlay(Color.white.opacity(0.08))
                        }
                    }
                }
                Divider().overlay(Color.white.opacity(0.08))
                if result.backgroundModes.isEmpty {
                    InfoRow(label : "后台模式", value : "无")
                } else {
                    stringList(title : "后台模式", values : result.backgroundModes)
                }
                if result.urlSchemes.isEmpty {
                    InfoRow(label : "URL Schemes", value : "无")
                } else {
                    stringList(title : "URL Schemes", values : result.urlSchemes)
                }
                if let arbitrary = result.allowsArbitraryLoads {
                    warningRow(label : "ATS 任意加载", warning : arbitrary, value : arbitrary ? "允许 ⚠️" : "不允许")
                } else {
                    InfoRow(label : "ATS 任意加载", value : "未声明（默认 ATS）")
                }
                if let web = result.allowsArbitraryLoadsInWebContent {
                    warningRow(label : "ATS Web 内容任意加载", warning : web, value : web ? "允许 ⚠️" : "不允许")
                }
                if let local = result.allowsLocalNetworking {
                    InfoRow(label : "ATS 本地网络", value : local ? "允许" : "不允许")
                }
                if !result.atsExceptionDomains.isEmpty {
                    stringList(title : "ATS 例外域名", values : result.atsExceptionDomains)
                }
                Divider().overlay(Color.white.opacity(0.08))
                if let manifest = result.privacyManifest {
                    InfoRow(label : "隐私清单", value : "已包含")
                    if let tracking = manifest.tracking {
                        warningRow(label : "隐私跟踪", warning : tracking, value : tracking ? "是 ⚠️" : "否")
                    }
                    InfoRow(label : "跟踪域名", value : "\(manifest.trackingDomainCount) 个")
                    InfoRow(label : "收集数据类型", value : "\(manifest.collectedDataTypeCount) 类")
                    InfoRow(label : "访问 API 类别", value : "\(manifest.accessedAPICategoryCount) 类")
                } else {
                    InfoRow(label : "隐私清单", value : "未包含 PrivacyInfo.xcprivacy")
                }
            }
        }
    }

    private func binaryCard(_ result : IPAInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("二进制", systemImage : "cpu")
                    .font(.headline)
                if !result.architectures.isEmpty {
                    InfoRow(label : "架构", value : result.architectures.joined(separator : "、"))
                } else {
                    InfoRow(label : "架构", value : "未识别")
                }
                if let encrypted = result.isEncrypted {
                    InfoRow(label : "加密状态", value : encrypted ? "已加密（cryptid ≠ 0）" : "未加密")
                } else {
                    InfoRow(label : "加密状态", value : "未检测到加密信息")
                }
                if let executableName = result.executableName {
                    InfoRow(label : "主二进制", value : executableName)
                }
                if let executableSize = result.executableSize {
                    InfoRow(label : "主二进制大小", value : Format.fileSize(executableSize))
                }
                if let count = result.linkedLibraryCount {
                    InfoRow(label : "LC_LOAD_DYLIB", value : "\(count) 个")
                }
                Divider().overlay(Color.white.opacity(0.08))
                Text("内嵌框架与 dylib（\(result.embeddedLibraries.count)）")
                    .font(.subheadline.weight(.semibold))
                if result.embeddedLibraries.isEmpty {
                    Text("Frameworks/ 里未发现内嵌框架或 dylib。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(result.embeddedLibraries.prefix(20))) { library in
                        HStack(spacing : 8) {
                            VStack(alignment : .leading, spacing : 1) {
                                Text(library.name)
                                    .font(.subheadline.weight(.medium))
                                Text(library.path)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Badge(text : library.kind, color : library.kind == "Framework" ? .blue : .purple)
                            Text(Format.fileSize(library.size))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if result.embeddedLibraries.count > 20 {
                        Text("还有 \(result.embeddedLibraries.count - 20) 个未显示。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func fileCard(_ result : IPAInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("文件构成", systemImage : "folder")
                    .font(.headline)
                InfoRow(label : "IPA 文件总数", value : "\(result.fileCount) 个")
                InfoRow(label : ".app 文件数", value : "\(result.appFileCount) 个")
                InfoRow(label : ".app 大小", value : Format.fileSize(result.appSize))
                Divider().overlay(Color.white.opacity(0.08))
                Text("最大的 5 个文件")
                    .font(.subheadline.weight(.semibold))
                ForEach(result.largestFiles) { file in
                    HStack(alignment : .firstTextBaseline, spacing : 8) {
                        Text(file.path)
                            .font(.caption)
                            .lineLimit(2)
                        Spacer()
                        Text(Format.fileSize(file.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider().overlay(Color.white.opacity(0.08))
                if result.pluginNames.isEmpty {
                    InfoRow(label : "PlugIns", value : "无")
                } else {
                    stringList(title : "PlugIns 清单", values : result.pluginNames)
                }
            }
        }
    }

    private func bottomActions(_ result : IPAInspection) -> some View {
        VStack(spacing : 10) {
            if recorded {
                Label("已记入 App ID 管家", systemImage : "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
                Button("查看管家") { selection = 0 }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth : .infinity)
            } else {
                Button {
                    record(result)
                } label : {
                    Label("记入 App ID 管家", systemImage : "tray.and.arrow.down")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("以今天为注册日期记入，之后可在管家页改日期和扩展数。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("重新选择 IPA") { showingImporter = true }
                .buttonStyle(.bordered)
        }
    }

    private func detailRow(label : String, value : String) -> some View {
        VStack(alignment : .leading, spacing : 2) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private func warningRow(label : String, warning : Bool, value : String) -> some View {
        HStack(alignment : .firstTextBaseline) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(warning ? .orange : .primary)
        }
    }

    private func expiryRow(label : String, date : Date) -> some View {
        let now = Date()
        let warning = date < now.addingTimeInterval(30 * 24 * 3600)
        let suffix = date < now ? "（已过期）" : warning ? "（即将到期）" : ""
        return warningRow(label : label, warning : warning, value : Format.date(date) + suffix)
    }

    @ViewBuilder
    private func stringList(title : String, values : [String]) -> some View {
        if !values.isEmpty {
            VStack(alignment : .leading, spacing : 4) {
                Text("\(title)（\(values.count)）")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(values.enumerated()), id : \.offset) { _, value in
                    Text("• \(value)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func suggestedExportName(_ result : IPAInspection) -> String {
        let fallbackName = result.bundleID.split(separator : ".").last.map(String.init) ?? "App"
        let name = sanitizedFileNameComponent(result.displayName, fallback : fallbackName)
        let versionText = result.version != "未知" && !result.version.isEmpty ? result.version : result.build
        let version = sanitizedFileNameComponent(versionText, fallback : "1.0")
        let ext = (result.fileName as NSString).pathExtension
        return ext.isEmpty ? "\(name)_\(version)" : "\(name)_\(version).\(ext)"
    }

    private func exportRenamed(_ result : IPAInspection) {
        isExporting = true
        let fileName = suggestedExportName(result)
        let bookmark = sourceBookmark
        let fallbackURL = sourceURL
        Task {
            do {
                let tempURL = try await Task.detached(priority : .userInitiated) {
                    try makeRenamedCopy(bookmark : bookmark, fallbackURL : fallbackURL, fileName : fileName)
                }.value
                lastExportURL = tempURL
                exportItem = ExportFileItem(url : tempURL)
            } catch {
                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isExporting = false
        }
    }

    private func teamIDText(_ result : IPAInspection, teamName : String) -> String {
        if let teamID = result.teamID {
            return "\(teamName)（\(teamID)）"
        }
        return teamName
    }

    private func record(_ result : IPAInspection) {
        let registration = Registration(
            appName : result.appName,
            bundleID : result.bundleID,
            extensionCount : result.extensions.count,
            registeredAt : Date(),
            note : "来自 IPA 体检：\(result.version) (\(result.build))"
        )
        store.add(registration)
        recorded = true
    }

    private func inspect(_ url : URL) {
        isWorking = true
        recorded = false
        copied = false
        sourceURL = url
        sourceBookmark = nil
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            sourceBookmark = try? url.bookmarkData(options : .withSecurityScope, includingResourceValuesForKeys : nil, relativeTo : nil)
            do {
                let result = try await Task.detached(priority : .userInitiated) {
                    try IPAInspector.inspect(url : url)
                }.value
                inspection = result
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isWorking = false
        }
    }
}
