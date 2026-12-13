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
    @State private var shareItem : ShareFileItem?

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
            .sheet(item : $shareItem) { item in
                ShareSheet(items : [item.url])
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
                Text("本地解析，不上传、不联网。会读出应用名称、Bundle ID、版本、最低系统、架构、扩展清单和签名信息，并算出它要占几个 App ID。")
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
            GlassCard {
                VStack(alignment : .leading, spacing : 10) {
                    HStack(spacing : 12) {
                        if let iconData = result.iconData, let image = UIImage(data : iconData) {
                            Image(uiImage : image)
                                .resizable()
                                .scaledToFill()
                                .frame(width : 64, height : 64)
                                .clipShape(RoundedRectangle(cornerRadius : 14, style : .continuous))
                        }
                        VStack(alignment : .leading, spacing : 2) {
                            Text(result.appName)
                                .font(.title3.weight(.bold))
                            Text(result.bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let pixelSize = result.iconPixelSize {
                                Text("图标 \(pixelSize)")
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
                    Divider().overlay(Color.white.opacity(0.08))
                    InfoRow(label : "版本", value : "\(result.version) (\(result.build))")
                    if let minOS = result.minOS {
                        InfoRow(label : "最低系统", value : "iOS \(minOS)")
                    }
                    if !result.architectures.isEmpty {
                        InfoRow(label : "架构", value : result.architectures.joined(separator : "、"))
                    }
                    InfoRow(label : "文件", value : "\(result.fileName) · \(Format.fileSize(result.fileSize))")
                }
            }

            GlassCard {
                VStack(alignment : .leading, spacing : 10) {
                    Label("扩展（\(result.extensions.count)）", systemImage : "puzzlepiece.extension")
                        .font(.headline)
                    if result.extensions.isEmpty {
                        Text("没有扩展，只占主 App 的 1 个 App ID。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(result.extensions) { ext in
                            VStack(alignment : .leading, spacing : 2) {
                                HStack {
                                    Text(ext.name)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Badge(text : "+1", color : .purple)
                                }
                                Text(ext.bundleID)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let point = ext.extensionPoint {
                                    Text(point)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            if ext.id != result.extensions.last?.id {
                                Divider().overlay(Color.white.opacity(0.08))
                            }
                        }
                    }
                }
            }

            GlassCard {
                VStack(alignment : .leading, spacing : 10) {
                    Label("签名", systemImage : "signature")
                        .font(.headline)
                    if result.teamName == nil && result.profileName == nil {
                        Text("IPA 里没有描述文件（未签名包），签名时将使用你的账号重新签。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        if let teamName = result.teamName {
                            InfoRow(label : "团队", value : teamIDText(result, teamName : teamName))
                        }
                        if let profileName = result.profileName {
                            InfoRow(label : "描述文件", value : profileName)
                        }
                        if let expiry = result.profileExpiry {
                            InfoRow(label : "描述文件到期", value : Format.date(expiry))
                        }
                        if let count = result.provisionedDeviceCount {
                            InfoRow(label : "已登记设备", value : "\(count) 台")
                        }
                    }
                }
            }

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
                if let iconData = result.iconData {
                    Button {
                        shareItem = makeShareItem(data : iconData, name : "\(result.bundleID)-icon.png")
                    } label : {
                        Label("保存图标", systemImage : "square.and.arrow.down")
                            .frame(maxWidth : .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button("重新选择 IPA") { showingImporter = true }
                    .buttonStyle(.bordered)
            }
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
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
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
