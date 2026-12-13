import SwiftUI
import UniformTypeIdentifiers

struct CertificateView : View {
    @State private var showingImporter = false
    @State private var result : CertificateInspectionResult?
    @State private var errorMessage : String?
    @State private var isPasswordError = false
    @State private var isWorking = false
    @State private var pendingURL : URL?
    @State private var pendingFileName : String = ""
    @State private var showingPassword = false
    @State private var password : String = ""

    private var allowedTypes : [UTType] {
        ["p12", "pfx", "cer", "crt", "der", "pem", "mobileprovision", "provisionprofile"]
            .compactMap { UTType(filenameExtension : $0) }
    }

    var body : some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing : 16) {
                        if let result {
                            resultView(result)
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
                        Text("正在读取证书…")
                            .font(.subheadline)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in : RoundedRectangle(cornerRadius : 20, style : .continuous))
                }
            }
            .navigationTitle("证书")
            .fileImporter(
                isPresented : $showingImporter,
                allowedContentTypes : allowedTypes.isEmpty ? [.data] : allowedTypes,
                allowsMultipleSelection : false
            ) { outcome in
                switch outcome {
                case .success(let urls) :
                    if let url = urls.first {
                        pick(url)
                    }
                case .failure(let error) :
                    errorMessage = error.localizedDescription
                    isPasswordError = false
                }
            }
            .sheet(isPresented : $showingPassword) {
                passwordSheet
            }
            .alert("读取失败", isPresented : Binding(
                get : { errorMessage != nil },
                set : { if !$0 { errorMessage = nil } }
            )) {
                if isPasswordError {
                    Button("重新输入") {
                        errorMessage = nil
                        showingPassword = true
                    }
                    Button("取消", role : .cancel) {}
                } else {
                    Button("好", role : .cancel) {}
                }
            } message : {
                Text(errorMessage ?? "")
            }
        }
    }

    private var emptyView : some View {
        GlassCard {
            VStack(spacing : 14) {
                Image(systemName : "seal")
                    .font(.system(size : 44))
                    .foregroundStyle(Theme.accentGradient)
                Text("选一个证书，看看什么时候到期")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("支持 P12、CER 和描述文件（mobileprovision）。全部在本机解析，不联网、不上传；P12 密码只在内存里用一次，不会保存。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    showingImporter = true
                } label : {
                    Label("选择证书文件", systemImage : "folder")
                        .frame(maxWidth : .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth : .infinity)
            .padding(.vertical, 12)
        }
    }

    private var passwordSheet : some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("P12 密码（没有密码就留空）", text : $password)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header : {
                    Text(pendingFileName)
                } footer : {
                    Text("密码只在本机内存里使用一次，不会保存，也不会联网。")
                }
            }
            .navigationTitle("输入 P12 密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement : .cancellationAction) {
                    Button("取消") {
                        password = ""
                        showingPassword = false
                    }
                }
                ToolbarItem(placement : .confirmationAction) {
                    Button("查看") {
                        showingPassword = false
                        if let pendingURL {
                            inspect(pendingURL, password : password)
                        }
                        password = ""
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    @ViewBuilder
    private func resultView(_ result : CertificateInspectionResult) -> some View {
        switch result {
        case .certificate(let details) :
            certificateCard(details, title : "证书")
            reselectButton
        case .provisioning(let details) :
            provisioningCard(details)
            if !details.certificates.isEmpty {
                ForEach(Array(details.certificates.enumerated()), id : \.offset) { index, certificate in
                    certificateCard(certificate, title : "内嵌证书 \(index + 1)")
                }
            }
            reselectButton
        }
    }

    private var reselectButton : some View {
        Button("重新选择文件") { showingImporter = true }
            .buttonStyle(.bordered)
    }

    private func certificateCard(_ details : CertificateDetails, title : String) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label(title, systemImage : "seal")
                    .font(.headline)
                statusView(notBefore : details.notBefore, notAfter : details.notAfter)
                if let commonName = details.commonName {
                    detailRow(label : "证书名称 (CN)", value : commonName)
                }
                if let subject = details.subject {
                    detailRow(label : "主体", value : subject)
                }
                if let issuer = details.issuer {
                    detailRow(label : "颁发者", value : issuer)
                }
                if let serial = details.serialNumber {
                    detailRow(label : "序列号", value : serial)
                }
                if let notBefore = details.notBefore {
                    InfoRow(label : "生效时间", value : fullDate(notBefore))
                }
                if let notAfter = details.notAfter {
                    InfoRow(label : "到期时间", value : fullDate(notAfter))
                }
                InfoRow(label : "私钥", value : details.hasPrivateKey ? "包含私钥" : "不含私钥")
                InfoRow(label : "自签名", value : details.isSelfSigned ? "是" : "否")
                if let algorithm = details.keyAlgorithm {
                    InfoRow(label : "密钥算法", value : algorithm)
                }
                detailRow(label : "SHA-256 指纹", value : details.fingerprintSHA256)
            }
        }
    }

    private func provisioningCard(_ details : ProvisioningDetails) -> some View {
        GlassCard {
            VStack(alignment : .leading, spacing : 10) {
                Label("描述文件", systemImage : "doc.badge.gearshape")
                    .font(.headline)
                statusView(notBefore : details.creationDate, notAfter : details.expirationDate)
                if let name = details.name {
                    detailRow(label : "名称", value : name)
                }
                if let teamName = details.teamName {
                    InfoRow(label : "团队", value : teamName)
                }
                if let teamID = details.teamID {
                    InfoRow(label : "Team ID", value : teamID)
                }
                if let appIDName = details.appIDName {
                    detailRow(label : "App ID 名称", value : appIDName)
                }
                if let appID = details.applicationIdentifier {
                    detailRow(label : "App ID", value : appID)
                }
                if let uuid = details.uuid {
                    detailRow(label : "UUID", value : uuid)
                }
                if let created = details.creationDate {
                    InfoRow(label : "创建时间", value : fullDate(created))
                }
                if let expiry = details.expirationDate {
                    InfoRow(label : "到期时间", value : fullDate(expiry))
                }
                if details.provisionsAllDevices {
                    InfoRow(label : "设备范围", value : "全部设备（企业分发）")
                } else if let count = details.deviceCount {
                    InfoRow(label : "已登记设备", value : "\(count) 台")
                }
                if let getTaskAllow = details.getTaskAllow {
                    warningRow(label : "可调试 (get-task-allow)", warning : getTaskAllow, value : getTaskAllow ? "是 ⚠️" : "否")
                }
                if let push = details.pushEnvironment {
                    InfoRow(label : "推送环境", value : push == "production" ? "生产（production）" : push == "development" ? "开发（development）" : push)
                }
                stringList(title : "App Groups", values : details.appGroups)
                stringList(title : "Associated Domains", values : details.associatedDomains)
                stringList(title : "Keychain Access Groups", values : details.keychainAccessGroups)
                stringList(title : "iCloud 容器", values : details.iCloudContainers)
            }
        }
    }

    @ViewBuilder
    private func statusView(notBefore : Date?, notAfter : Date?) -> some View {
        let now = Date()
        if let notBefore, now < notBefore {
            statusBadge(text : "尚未生效 · \(fullDate(notBefore)) 起", color : .blue)
        } else if let notAfter {
            let days = Calendar.current.dateComponents([.day], from : now, to : notAfter).day ?? 0
            if notAfter < now {
                statusBadge(text : "已过期 \(abs(days)) 天", color : .red)
            } else if days <= 30 {
                statusBadge(text : "还剩 \(days) 天", color : .orange)
            } else {
                statusBadge(text : "还剩 \(days) 天", color : .green)
            }
        }
    }

    private func statusBadge(text : String, color : Color) -> some View {
        HStack(spacing : 8) {
            Image(systemName : color == .red ? "xmark.octagon.fill" : color == .orange ? "exclamationmark.triangle.fill" : color == .blue ? "clock.fill" : "checkmark.circle.fill")
                .foregroundStyle(color)
            Text(text)
                .font(.headline)
                .foregroundStyle(color)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(0.14), in : RoundedRectangle(cornerRadius : 12, style : .continuous))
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

    private func fullDate(_ date : Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier : "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from : date)
    }

    private func pick(_ url : URL) {
        pendingURL = url
        pendingFileName = url.lastPathComponent
        if CertificateInspector.isP12(fileName : url.lastPathComponent) {
            password = ""
            showingPassword = true
        } else {
            inspect(url, password : nil)
        }
    }

    private func inspect(_ url : URL, password : String?) {
        isWorking = true
        Task {
            do {
                let outcome = try await Task.detached(priority : .userInitiated) {
                    try CertificateInspector.inspect(url : url, password : password)
                }.value
                result = outcome
            } catch let error as CertificateError {
                errorMessage = error.errorDescription
                if case .wrongPassword = error {
                    isPasswordError = true
                } else {
                    isPasswordError = false
                }
            } catch {
                errorMessage = error.localizedDescription
                isPasswordError = false
            }
            isWorking = false
        }
    }
}
