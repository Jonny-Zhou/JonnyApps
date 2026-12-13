import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: RegistrationStore
    @Environment(\.openURL) private var openURL
    @AppStorage("appIDLimit") private var limit: Int = 10

    @State private var showingClearConfirm = false
    @State private var classicFailed = false

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("App ID 上限", systemImage: "number.circle")
                                    .font(.headline)
                                Stepper("上限：\(limit) 个", value: $limit, in: 1...100)
                                Text("免费 Apple ID 是 10 个/周。付费开发者账号没有这个限制，可以调大。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("快捷入口", systemImage: "arrow.up.forward.app")
                                    .font(.headline)
                                Button {
                                    openClassic()
                                } label: {
                                    Label("打开 AltStore Classic", systemImage: "arrow.up.forward.square")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("数据", systemImage: "externaldrive")
                                    .font(.headline)
                                InfoRow(label: "注册记录", value: "\(store.registrations.count) 条")
                                Text("记录只存在本机 Documents，不联网、不上传。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("清空全部记录", role: .destructive) {
                                    showingClearConfirm = true
                                }
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("关于", systemImage: "info.circle")
                                    .font(.headline)
                                InfoRow(label: "Jonny's Beta", value: appVersion)
                                Text("App ID 管家 + IPA 体检：装应用前先算要占几个 App ID，注册后盯着它们什么时候释放。")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("设置")
            .confirmationDialog("清空全部注册记录？", isPresented: $showingClearConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) { store.deleteAll() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只删本机记录，不影响已注册的 App ID。")
            }
            .alert("打不开 Classic", isPresented: $classicFailed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("没有检测到 AltStore Classic，或者它没有响应跳转。")
            }
        }
    }

    private func openClassic() {
        guard let url = URL(string: "altstore-classic://") else { return }
        openURL(url) { success in
            if !success {
                classicFailed = true
            }
        }
    }
}
