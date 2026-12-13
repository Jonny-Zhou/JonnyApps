import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct APKInspectionView : View {
    @State private var showingImporter = false
    @State private var inspection : APKInspection?
    @State private var errorMessage : String?
    @State private var isWorking = false
    @State private var copied = false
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
                        Text("正在解析 APK…")
                            .font(.subheadline)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in : RoundedRectangle(cornerRadius : 20, style : .continuous))
                }
            }
            .navigationTitle("APK 体检")
            .fileImporter(
                isPresented : $showingImporter,
                allowedContentTypes : [UTType(filenameExtension : "apk") ?? .data],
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
                Image(systemName : "shippingbox")
                    .font(.system(size : 44))
                    .foregroundStyle(Theme.accentGradient)
                Text("选一个 APK，看看它是什么来头")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("本地解析，不上传、不联网。会读出包名、版本、兼容的 Android 版本与 CPU 架构、权限清单、组件数量和签名信息。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    showingImporter = true
                } label : {
                    Label("选择 APK 文件", systemImage : "folder")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth : .infinity)
            .padding(.vertical, 12)
        }
    }

    private func resultView(_ result : APKInspection) -> some View {
        VStack(spacing : 16) {
            headerCard(result)
            compatCard(result)
            permissionCard(result)
            componentCard(result)
            securityCard(result)
            fileCard(result)
            actionsView(result)
        }
    }

    private func headerCard(_ result : APKInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                HStack(spacing : 12) {
                    if let iconData = result.iconData, let image = UIImage(data : iconData) {
                        Image(uiImage : image)
                            .resizable()
                            .scaledToFill()
                            .frame(width : 64, height : 64)
                            .clipShape(RoundedRectangle(cornerRadius : 14, style : .continuous))
                    } else {
                        Image(systemName : "shippingbox")
                            .font(.system(size : 30))
                            .foregroundStyle(Theme.accentGradient)
                            .frame(width : 64, height : 64)
                            .background(Color.white.opacity(0.06), in : RoundedRectangle(cornerRadius : 14, style : .continuous))
                    }
                    VStack(alignment : .leading, spacing : 2) {
                        Text(result.displayName)
                            .font(.title3.weight(.bold))
                        Text(result.packageName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let note = result.iconNote {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                }
                Divider().overlay(Color.white.opacity(0.08))
                if let versionName = result.versionName {
                    InfoRow(label : "版本", value : versionName)
                }
                if let code = result.fullVersionCode {
                    InfoRow(label : "versionCode", value : code)
                }
                InfoRow(label : "文件", value : "\(result.fileName) · \(Format.fileSize(result.fileSize))")
            }
        }
    }

    private func compatCard(_ result : APKInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("版本与兼容性", systemImage : "iphone.gen3")
                    .font(.headline)
                if let minSdk = result.minSdk {
                    InfoRow(label : "最低兼容", value : "Android \(APKInspector.androidVersionName(forSdk : minSdk))（API \(minSdk)）")
                }
                if let targetSdk = result.targetSdk {
                    InfoRow(label : "目标版本", value : "Android \(APKInspector.androidVersionName(forSdk : targetSdk))（API \(targetSdk)）")
                }
                if let maxSdk = result.maxSdk {
                    InfoRow(label : "最高兼容", value : "Android \(APKInspector.androidVersionName(forSdk : maxSdk))（API \(maxSdk)）")
                }
                if let compileSdk = result.compileSdk {
                    InfoRow(label : "编译版本", value : "API \(compileSdk)\(result.compileSdkCodename.map { "（\($0)）" } ?? "")")
                }
                if !result.abis.isEmpty {
                    InfoRow(label : "CPU 架构", value : result.abis.joined(separator : "、"))
                } else {
                    InfoRow(label : "CPU 架构", value : "无原生库（纯 Java/Kotlin）")
                }
                if let screens = result.screensText {
                    InfoRow(label : "屏幕支持", value : screens)
                }
                if !result.features.isEmpty {
                    Divider().overlay(Color.white.opacity(0.08))
                    Text("硬件特性（\(result.features.count)）")
                        .font(.subheadline.weight(.semibold))
                    ForEach(result.features) { feature in
                        HStack {
                            Text(featureChineseName(feature.name))
                                .font(.subheadline)
                            Spacer()
                            Badge(text : feature.required ? "必需" : "可选", color : feature.required ? .orange : .blue)
                        }
                    }
                }
            }
        }
    }

    private func permissionCard(_ result : APKInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("权限（\(result.permissions.count)）", systemImage : "lock.shield")
                    .font(.headline)
                if result.permissions.isEmpty {
                    Text("没有声明任何权限。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    if !result.dangerousPermissions.isEmpty {
                        Text("其中敏感权限 \(result.dangerousPermissions.count) 项，已标橙。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    ForEach(result.permissions) { permission in
                        HStack(spacing : 8) {
                            VStack(alignment : .leading, spacing : 1) {
                                Text(permission.chineseName ?? permission.shortName)
                                    .font(.subheadline.weight(.medium))
                                Text(permission.name)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            if permission.isDangerous {
                                Badge(text : "敏感", color : .orange)
                            }
                        }
                        if permission.id != result.permissions.last?.id {
                            Divider().overlay(Color.white.opacity(0.08))
                        }
                    }
                }
            }
        }
    }

    private func componentCard(_ result : APKInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("组件", systemImage : "square.grid.2x2")
                    .font(.headline)
                InfoRow(label : "Activity", value : "\(result.activityCount) 个")
                InfoRow(label : "Service", value : "\(result.serviceCount) 个")
                InfoRow(label : "Receiver", value : "\(result.receiverCount) 个")
                InfoRow(label : "Provider", value : "\(result.providerCount) 个")
                HStack(alignment : .firstTextBaseline) {
                    Text("对外暴露")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(result.exportedCount) 个")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(result.exportedCount > 0 ? .orange : .primary)
                }
                if let main = result.mainActivity {
                    InfoRow(label : "主入口", value : main)
                }
                if let appClass = result.applicationClass {
                    InfoRow(label : "Application 类", value : appClass)
                }
            }
        }
    }

    private func securityCard(_ result : APKInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("签名与安全", systemImage : "signature")
                    .font(.headline)
                if result.signingSchemes.isEmpty {
                    Text("未检测到签名（未签名包）。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    InfoRow(label : "签名方案", value : result.signingSchemes.joined(separator : " + "))
                }
                if let subject = result.certSubjectCN {
                    InfoRow(label : "证书主体", value : subject)
                }
                if let issuer = result.certIssuerCN {
                    InfoRow(label : "签发者", value : issuer)
                }
                if let sha = result.certSHA256 {
                    VStack(alignment : .leading, spacing : 2) {
                        Text("证书 SHA-256")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(sha)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                Divider().overlay(Color.white.opacity(0.08))
                securityRow(label : "可调试 (debuggable)", warning : result.debuggable, value : result.debuggable ? "是 ⚠️" : "否")
                if let cleartext = result.usesCleartextTraffic {
                    securityRow(label : "明文 HTTP", warning : cleartext, value : cleartext ? "允许 ⚠️" : "不允许")
                }
                if let backup = result.allowBackup {
                    securityRow(label : "允许备份数据", warning : backup, value : backup ? "允许" : "不允许")
                }
                securityRow(label : "大内存堆 (largeHeap)", warning : false, value : result.largeHeap ? "是" : "否")
            }
        }
    }

    private func securityRow(label : String, warning : Bool, value : String) -> some View {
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

    private func fileCard(_ result : APKInspection) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("文件", systemImage : "doc")
                    .font(.headline)
                InfoRow(label : "APK 大小", value : Format.fileSize(result.fileSize))
                InfoRow(label : "条目总数", value : "\(result.entryCount) 个")
                InfoRow(label : "DEX", value : "\(result.dexCount) 个 · \(Format.fileSize(result.dexSize))")
                InfoRow(label : "原生库", value : Format.fileSize(result.nativeLibSize))
            }
        }
    }

    private func actionsView(_ result : APKInspection) -> some View {
        VStack(spacing : 10) {
            Button {
                UIPasteboard.general.string = result.summaryText
                copied = true
            } label : {
                Label(copied ? "已复制摘要" : "复制摘要", systemImage : copied ? "checkmark.circle.fill" : "doc.on.doc")
                    .frame(maxWidth : .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            if let iconData = result.iconData {
                Button {
                    shareItem = makeShareItem(data : iconData, name : "\(result.packageName)-icon.png")
                } label : {
                    Label("保存图标", systemImage : "square.and.arrow.down")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.bordered)
            }

            Button("重新选择 APK") { showingImporter = true }
                .buttonStyle(.bordered)
        }
    }

    private func featureChineseName(_ name : String) -> String {
        let map : [String : String] = [
            "android.hardware.camera": "摄像头",
            "android.hardware.camera.autofocus": "摄像头自动对焦",
            "android.hardware.camera.flash": "闪光灯",
            "android.hardware.bluetooth": "蓝牙",
            "android.hardware.bluetooth_le": "低功耗蓝牙",
            "android.hardware.wifi": "Wi-Fi",
            "android.hardware.nfc": "NFC",
            "android.hardware.location": "定位",
            "android.hardware.location.gps": "GPS",
            "android.hardware.location.network": "网络定位",
            "android.hardware.microphone": "麦克风",
            "android.hardware.sensor.accelerometer": "加速度传感器",
            "android.hardware.sensor.gyroscope": "陀螺仪",
            "android.hardware.sensor.compass": "指南针",
            "android.hardware.touchscreen": "触摸屏",
            "android.hardware.fingerprint": "指纹识别",
            "android.hardware.telephony": "电话功能",
            "android.hardware.usb.host": "USB 主机",
            "android.software.leanback": "电视界面 (Leanback)",
            "android.hardware.type.watch": "手表设备",
        ]
        return map[name] ?? name
    }

    private func inspect(_ url : URL) {
        isWorking = true
        copied = false
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let result = try await Task.detached(priority : .userInitiated) {
                    try APKInspector.inspect(url : url)
                }.value
                inspection = result
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isWorking = false
        }
    }
}

// MARK: - 分享（保存图标）

struct ShareFileItem : Identifiable {
    var id = UUID()
    var url : URL
}

func makeShareItem(data : Data, name : String) -> ShareFileItem? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do {
        try data.write(to : url, options : .atomic)
        return ShareFileItem(url : url)
    } catch {
        return nil
    }
}

struct ShareSheet : UIViewControllerRepresentable {
    var items : [Any]

    func makeUIViewController(context : Context) -> UIActivityViewController {
        UIActivityViewController(activityItems : items, applicationActivities : nil)
    }

    func updateUIViewController(_ controller : UIActivityViewController, context : Context) {}
}
