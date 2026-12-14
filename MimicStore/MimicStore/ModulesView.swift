//
//  ModulesView.swift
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

// MARK: - 模块管理

struct ModulesView: View {
    @EnvironmentObject var store: MimicStoreStore

    @State private var showImporter = false
    @State private var selectedModule: MimicModule?
    @State private var pendingDelete: MimicModule?
    @State private var signatureStates: [UUID: Bool] = [:]
    @State private var notice: String?

    private var globalModules: [MimicModule] {
        store.modules.filter { $0.scope == .global }
    }

    private var scopedModules: [MimicModule] {
        store.modules.filter { $0.scope != .global }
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

                if store.modules.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("还没有模块", systemImage: "puzzlepiece.extension")
                        } description: {
                            Text("导入 .dylib 模块后，可选择注入全部应用或指定应用。")
                        } actions: {
                            Button("添加模块") { showImporter = true }
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    if !globalModules.isEmpty {
                        Section {
                            ForEach(globalModules) { module in
                                moduleRow(module)
                            }
                        } header: {
                            Text("全部应用")
                        } footer: {
                            Text("启用的模块会在应用下次启动时注入；已运行的应用需关闭后重新打开。")
                        }
                    }
                    if !scopedModules.isEmpty {
                        Section("指定应用") {
                            ForEach(scopedModules) { module in
                                moduleRow(module)
                            }
                        }
                    }
                }
            }
            .navigationTitle("模块")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 19, weight: .semibold))
                            .frame(width: 54, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加模块")
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [UTType(filenameExtension: "dylib") ?? .data],
                allowsMultipleSelection: true
            ) { result in
                handleImport(result)
            }
            .sheet(item: $selectedModule) { module in
                ModuleDetailView(module: module) {
                    refreshSignatureStates()
                }
            }
            .confirmationDialog("删除模块「\(pendingDelete?.displayName ?? "")」？模块文件会一并删除。",
                                isPresented: Binding(get: { pendingDelete != nil },
                                                     set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible) {
                Button("删除模块", role: .destructive) {
                    if let module = pendingDelete {
                        store.deleteModule(module)
                        signatureStates[module.id] = nil
                    }
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            }
            .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(notice ?? "")
            }
            .onAppear { refreshSignatureStates() }
            .onChange(of: store.modules) { _, _ in refreshSignatureStates() }
        }
    }

    private func moduleRow(_ module: MimicModule) -> some View {
        HStack(spacing: 12) {
            Button { selectedModule = module } label: {
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(module.enabled ? Color.accentColor : Color.secondary)
                        .frame(width: 36, height: 36)
                        .background(Color.secondary.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 9))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(module.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(module.enabled ? Color.primary : Color.secondary)
                        Text(moduleMetaText(module))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        signatureBadge(module)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Toggle("", isOn: Binding(
                get: { module.enabled },
                set: { store.setModuleEnabled(module, enabled: $0) }))
                .labelsHidden()
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                pendingDelete = module
            } label: { Label("删除", systemImage: "trash") }
        }
        .contextMenu {
            Button { selectedModule = module } label: {
                Label("模块详情", systemImage: "info.circle")
            }
            Button {
                store.setModuleEnabled(module, enabled: !module.enabled)
            } label: {
                Label(module.enabled ? "停用" : "启用",
                      systemImage: module.enabled ? "pause.circle" : "play.circle")
            }
            Divider()
            Button(role: .destructive) { pendingDelete = module } label: {
                Label("删除模块", systemImage: "trash")
            }
        }
    }

    private func moduleMetaText(_ module: MimicModule) -> String {
        var parts: [String] = []
        if !module.version.isEmpty { parts.append("v\(module.version)") }
        parts.append(ByteCountFormatter.string(fromByteCount: module.sizeBytes, countStyle: .file))
        switch module.scope {
        case .global:
            parts.append("全部应用")
        case .apps(let ids):
            let names = store.apps.filter { ids.contains($0.id) }.map(\.name)
            parts.append(names.isEmpty ? "未指定应用" : names.joined(separator: "、"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func signatureBadge(_ module: MimicModule) -> some View {
        if HostEnvironment.isGuestHosted {
            badge(text: "容器内无法校验签名", color: .gray)
        } else if let valid = signatureStates[module.id] {
            badge(text: valid ? "已签名" : "未签名",
                  color: valid ? .green : .orange)
        } else {
            badge(text: "校验中…", color: .gray)
        }
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    /// 后台逐个校验模块签名，结果回主线程更新徽章。
    private func refreshSignatureStates() {
        guard !HostEnvironment.isGuestHosted else { return }
        let files = store.modules.map { ($0.id, store.moduleFileURL(for: $0)) }
        Task.detached(priority: .utility) {
            var states: [UUID: Bool] = [:]
            for (id, url) in files {
                states[id] = FileManager.default.fileExists(atPath: url.path)
                    && MimicSigner.verifyFile(at: url)
            }
            await MainActor.run { signatureStates = states }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var imported: [String] = []
            var failures: [String] = []
            for url in urls {
                do {
                    let module = try store.importModule(at: url)
                    imported.append(module.displayName)
                } catch {
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            if !imported.isEmpty {
                notice = "已导入模块：\(imported.joined(separator: "、"))。默认注入全部应用，可在模块详情里调整。"
                    + (failures.isEmpty ? "" : "\n失败：\(failures.joined(separator: "；"))")
            } else if !failures.isEmpty {
                notice = "导入失败：\(failures.joined(separator: "；"))"
            }
            refreshSignatureStates()
        case .failure(let error):
            notice = "选择模块失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 模块详情

struct ModuleDetailView: View {
    @EnvironmentObject var store: MimicStoreStore
    @Environment(\.dismiss) var dismiss
    let module: MimicModule
    var onChange: () -> Void = {}

    @State private var isGlobalScope = true
    @State private var selectedAppIDs: Set<UUID> = []
    @State private var signatureValid: Bool?
    @State private var isResigning = false
    @State private var notice: String?
    @State private var confirmDelete = false

    private var current: MimicModule {
        store.modules.first { $0.id == module.id } ?? module
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 56, height: 56)
                            .background(Color.secondary.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(current.displayName).font(.title3.bold()).lineLimit(1)
                            Text(current.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Toggle("启用模块", isOn: Binding(
                        get: { current.enabled },
                        set: { store.setModuleEnabled(current, enabled: $0); onChange() }))
                }

                Section("注入范围") {
                    Picker("范围", selection: $isGlobalScope) {
                        Text("全部应用").tag(true)
                        Text("指定应用").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: isGlobalScope) { _, _ in applyScope() }

                    if !isGlobalScope {
                        if store.apps.isEmpty {
                            Text("还没有已安装应用，先到「应用」页安装。")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            ForEach(store.apps) { app in
                                Button {
                                    toggleApp(app)
                                } label: {
                                    HStack(spacing: 12) {
                                        AppIconView(app: app, size: 36, cornerRadius: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(app.name).foregroundStyle(Color.primary)
                                            Text(app.bundleIdentifier)
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        if selectedAppIDs.contains(app.id) {
                                            Image(systemName: "checkmark")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Section("签名") {
                    if HostEnvironment.isGuestHosted {
                        Label(HostEnvironment.guestHostedNotice, systemImage: "info.circle")
                            .font(.subheadline).foregroundStyle(.orange)
                    } else {
                        LabeledContent("状态", value: signatureText)
                        Button {
                            Task { await resign() }
                        } label: {
                            if isResigning {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text("正在签名…")
                                }
                            } else {
                                Label("重新签名", systemImage: "signature")
                            }
                        }
                        .disabled(isResigning)
                    }
                }

                Section("信息") {
                    LabeledContent("版本", value: current.version.isEmpty ? "未知" : current.version)
                    LabeledContent("大小",
                                   value: ByteCountFormatter.string(fromByteCount: current.sizeBytes,
                                                                    countStyle: .file))
                    LabeledContent("添加时间",
                                   value: current.addedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("文件名", value: current.fileName)
                }

                Section {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("删除模块", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("模块详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .onAppear {
                switch current.scope {
                case .global:
                    isGlobalScope = true
                    selectedAppIDs = []
                case .apps(let ids):
                    isGlobalScope = false
                    selectedAppIDs = Set(ids)
                }
                refreshSignature()
            }
            .confirmationDialog("删除模块「\(current.displayName)」？模块文件会一并删除。",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除模块", role: .destructive) {
                    store.deleteModule(current)
                    onChange()
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(notice ?? "")
            }
        }
    }

    private var signatureText: String {
        guard let signatureValid else { return "校验中…" }
        return signatureValid ? "已签名" : "未签名（注入时会自动签名）"
    }

    private func applyScope() {
        store.setModuleScope(current, scope: isGlobalScope ? .global : .apps(Array(selectedAppIDs)))
        onChange()
    }

    private func toggleApp(_ app: MimicApp) {
        if selectedAppIDs.contains(app.id) {
            selectedAppIDs.remove(app.id)
        } else {
            selectedAppIDs.insert(app.id)
        }
        applyScope()
    }

    private func refreshSignature() {
        signatureValid = store.moduleSignatureValid(current)
    }

    private func resign() async {
        isResigning = true
        defer { isResigning = false }
        do {
            try await store.resignModule(current)
            refreshSignature()
            onChange()
            notice = signatureValid == true ? "重新签名完成，校验通过。" : "已重新签名，但校验仍未通过，请查看「配置」页的签名日志。"
        } catch {
            notice = "重新签名失败：\(error.localizedDescription)"
        }
    }
}
