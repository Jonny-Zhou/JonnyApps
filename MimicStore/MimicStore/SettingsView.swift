import SwiftUI
import PhotosUI

struct SettingsView: View {
    @ObservedObject var store: DesktopStore
    var onClose: () -> Void

    @State private var pickerItem: PhotosPickerItem?
    @State private var showPicker = false

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack {
                List {
                    wallpaperSection
                    upcomingSection
                    aboutSection
                }
                .navigationTitle("设置")
            }
            bottomBar
        }
        .background(Color(.systemBackground))
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await MainActor.run {
                        store.setWallpaper(data: data)
                    }
                }
            }
        }
    }

    // MARK: 壁纸

    private var wallpaperSection: some View {
        Section("壁纸") {
            wallpaperPreview
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            Button {
                showPicker = true
            } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
            if store.wallpaperImage != nil {
                Button(role: .destructive) {
                    store.resetWallpaper()
                } label: {
                    Label("恢复默认壁纸", systemImage: "arrow.counterclockwise")
                }
            }
        }
    }

    private var wallpaperPreview: some View {
        Group {
            if let image = store.wallpaperImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                DefaultWallpaperView()
            }
        }
        .frame(height: 170)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: 即将推出

    private var upcomingSection: some View {
        Section {
            upcomingRow("应用管理", symbol: "square.grid.2x2")
            upcomingRow("源管理", symbol: "books.vertical")
            upcomingRow("模块管理", symbol: "puzzlepiece.extension")
        } header: {
            Text("商店")
        } footer: {
            Text("桌面预览版暂未开放，后续版本陆续加入。")
        }
    }

    private func upcomingRow(_ title: String, symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .foregroundStyle(.secondary)
            Spacer()
            Text("即将推出")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 关于

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("应用", value: "MimicStore")
            LabeledContent("版本", value: version)
            LabeledContent("Bundle ID", value: "com.jonny.mimicstore")
            Text("拟态商店的桌面预览：先把桌面做对，商店功能随后长在桌面上。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.9"
    }

    // MARK: 底部 Home 栏（与 ZC 的 HomeButtonBar 一致：52pt 圆玻璃按钮 + AssistiveTouch 圆环）

    private var bottomBar: some View {
        HStack {
            Spacer()
            Button {
                onClose()
            } label: {
                ZStack {
                    ForEach(Array([(40.0, 0.12), (32.0, 0.22), (24.0, 0.92)].enumerated()), id: \.offset) { _, ring in
                        Circle()
                            .fill(Color.white.opacity(ring.1))
                            .frame(width: ring.0, height: ring.0)
                    }
                }
                .frame(width: 52, height: 52)
                .background {
                    if #available(iOS 26.0, *) {
                        Color.clear.glassEffect(.regular.tint(Color.black.opacity(0.32)).interactive(), in: .circle)
                    } else {
                        Circle()
                            .fill(Color.black.opacity(0.32))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                    }
                }
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.vertical, 8)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    if value.translation.height < -36 {
                        onClose()
                    }
                }
        )
    }
}
