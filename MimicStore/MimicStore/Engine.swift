//
//  Engine.swift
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
//  宿主侧客体引擎（0.2.0）：签名编排（MimicSigner）、客体启动与场景托管
//  （MimicGuestLauncher + MimicSceneHost）、模块准备、证书与签名日志存储。
//  客体包与数据沿用 0.1.0 布局：Documents/Apps/<uuid>/{Payload,Data}。
//

import Foundation
import UIKit
import UniformTypeIdentifiers

// MARK: - 错误

enum LiveGuestEngineError: Error, LocalizedError {
    case noCertificate
    case signFailed(String)
    case launchFailed(String)
    case appBundleMissing(String)
    case containerMode

    var errorDescription: String? {
        switch self {
        case .noCertificate:
            return "还没有导入签名证书。请到「设置 → 证书与签名」导入 P12 证书（或从 SideStore 导入）后再试。"
        case .signFailed(let detail):
            return "签名失败：\(detail)"
        case .launchFailed(let detail):
            return "打开应用失败：\(detail)"
        case .appBundleMissing(let name):
            return "找不到「\(name)」的应用包，可能已被移动或删除，请重新安装。"
        case .containerMode:
            return "当前在容器内运行，客体启动需独立安装 MimicStore 后使用。"
        }
    }
}

// MARK: - 运行环境检测

/// MimicStore 是独立安装运行，还是作为客体跑在 LC/ZC 等容器里。
/// 独立安装的主包位于 /private/var/containers/Bundle/Application/<uuid>/ 下；
/// 容器客体的主包位于宿主数据容器内，且没有自己的 LiveProcess 扩展可用。
/// 容器内只提供界面预览：客体启动、签名、测试签名等独立安装能力一律软失败，
/// 绝不让启动路径崩溃（0.2.0 容器内闪退的教训）。
enum HostEnvironment {
    static let guestHostedNotice = "当前在容器内运行，客体启动与签名需独立安装 MimicStore 后使用；应用列表、源、模块与配置可正常预览。"

    static let isGuestHosted: Bool = {
        let bundlePath = Bundle.main.bundlePath
        let standaloneLocation = bundlePath.hasPrefix("/private/var/containers/Bundle/Application/")
        if !standaloneLocation { return true }
        // 独立位置但扩展缺失（安装不完整）同样按容器模式降级，避免运行时崩溃。
        guard let plugIns = Bundle.main.builtInPlugInsPath else { return true }
        let appex = (plugIns as NSString).appendingPathComponent("LiveProcess.appex")
        return !FileManager.default.fileExists(atPath: appex)
    }()
}

// MARK: - 证书存储

/// 证书信息（设置页展示用）。
struct CertificateInfo {
    var team: String
    var expiry: Date?
    var name: String
}

/// P12 证书与密码存放在 App Group 的 UserDefaults 里，
/// 组标识经 MimicSigner 解析（SideStore 重签会给组加团队后缀）。
enum CertificateStore {
    static let dataKey = "MimicCertificateData"
    static let passwordKey = "MimicCertificatePassword"
    /// 客体启动失败时由客体引导代码写入的错误信息键。
    static let lastLaunchErrorKey = "MimicLastLaunchError"

    static var groupID: String { MimicSigner.resolvedAppGroupID() }

    static var defaults: UserDefaults {
        UserDefaults(suiteName: groupID) ?? .standard
    }

    static func save(data: Data, password: String) {
        defaults.set(data, forKey: dataKey)
        defaults.set(password, forKey: passwordKey)
    }

    static func load() -> (data: Data, password: String)? {
        guard let data = defaults.data(forKey: dataKey) else { return nil }
        return (data, defaults.string(forKey: passwordKey) ?? "")
    }

    static var hasCertificate: Bool { load() != nil }

    static func clear() {
        defaults.removeObject(forKey: dataKey)
        defaults.removeObject(forKey: passwordKey)
    }

    static func info() -> CertificateInfo? {
        guard let cert = load() else { return nil }
        do {
            let dict = try MimicSigner.certificateInfo(forData: cert.data, password: cert.password)
            return CertificateInfo(
                team: dict["team"] as? String ?? "",
                expiry: dict["expiry"] as? Date,
                name: dict["name"] as? String ?? "")
        } catch {
            return nil
        }
    }
}

// MARK: - 签名日志

/// 签名日志落盘到 Documents/MimicStore-sign.log，设置页可查看与分享。
enum SignLog {
    private static let queue = DispatchQueue(label: "com.jonny.mimicstore.signlog")

    static var fileURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("MimicStore-sign.log")
    }

    static func append(_ message: String) {
        queue.async {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let line = "[\(formatter.string(from: Date()))] \(message)\n"
            let url = fileURL
            if !FileManager.default.fileExists(atPath: url.path) {
                try? line.write(to: url, atomically: true, encoding: .utf8)
                return
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                if let data = line.data(using: .utf8) { handle.write(data) }
                try? handle.close()
            }
        }
    }

    static func readAll() -> String {
        queue.sync {
            (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "（暂无签名日志）"
        }
    }

    static func clear() {
        queue.sync {
            try? "".write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - 安装来源检测（免 JIT 证书刷新用）

/// MimicStore 是被哪个签名工具安装的。检测方式与 LC 一致：
/// 先看 SideStore/AltStore 为已装应用登记的 UTType
/// （io.sidestore.Installed.<BID> / io.altstore.Installed.<BID>），
/// 再看自身 entitlements 里带团队后缀的共享组。
enum InstallerKind: String {
    case sideStore = "SideStore"
    case altStore = "AltStore"
    case unknown = "未知"

    /// 证书导出回调的 URL scheme（SideStore/AltStore Classic 支持
    /// <scheme>://certificate?callback_template=… 导出签名证书）。
    var certificateScheme: String? {
        switch self {
        case .sideStore: return "sidestore"
        case .altStore: return "altstore-classic"
        case .unknown: return nil
        }
    }
}

enum InstallerDetector {
    // UTTypeCopyDeclaration 已从 iOS 27 SDK 的存根中移除，运行时 dlsym 解析。
    private typealias CopyDeclarationFn = @convention(c) (CFString) -> CFDictionary?
    private static let copyDeclaration: CopyDeclarationFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "UTTypeCopyDeclaration") else {
            return nil
        }
        return unsafeBitCast(sym, to: CopyDeclarationFn.self)
    }()

    static func detect() -> InstallerKind {
        let bid = Bundle.main.bundleIdentifier ?? "com.jonny.mimicstore"
        if copyDeclaration?("io.sidestore.Installed.\(bid)" as CFString) != nil {
            return .sideStore
        }
        if copyDeclaration?("io.altstore.Installed.\(bid)" as CFString) != nil {
            return .altStore
        }
        if let group = MimicSigner.resolvedGroupID(containing: "SideStore"),
           group != "group.com.SideStore.SideStore" {
            return .sideStore
        }
        if let group = MimicSigner.resolvedGroupID(containing: "AltStore"),
           group != "group.com.rileytestut.AltStore" {
            return .altStore
        }
        return .unknown
    }

    /// 向安装工具索取证书的 URL：工具会回调 mimicstore://certificate?cert=…&password=…。
    static func certificateRequestURL(for kind: InstallerKind) -> URL? {
        guard let scheme = kind.certificateScheme else { return nil }
        let template = "mimicstore://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)"
        let encoded = template.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? template
        return URL(string: "\(scheme)://certificate?callback_template=\(encoded)")
    }
}

// MARK: - 客体引擎

/// 客体引擎：签名、启动、关闭、前后台切换。
/// 运行状态经 @Published 暴露，Store 用 Combine 镜像给界面。
@MainActor
final class LiveGuestEngine: ObservableObject {
    @Published private(set) var runningIDs: Set<UUID> = []
    @Published private(set) var activeGuestID: UUID?

    private let launcher = MimicGuestLauncher.shared()
    private let fm = FileManager.default
    private var lastTerminationMessages: [UUID: String] = [:]

    init() {
        launcher.onGuestTerminated = { [weak self] guestID, error in
            guard let uuid = UUID(uuidString: guestID) else { return }
            Task { @MainActor in
                self?.handleTermination(uuid: uuid, error: error)
            }
        }
    }

    private func handleTermination(uuid: UUID, error: Error?) {
        runningIDs.remove(uuid)
        if activeGuestID == uuid { activeGuestID = nil }
        if let error {
            lastTerminationMessages[uuid] = error.localizedDescription
        }
    }

    // MARK: 路径

    private var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func bundleURL(for app: MimicApp) -> URL {
        documentsURL.appendingPathComponent(app.payloadRelativePath)
    }

    private func containerURL(for app: MimicApp) -> URL {
        documentsURL.appendingPathComponent(app.dataRelativePath)
    }

    private var globalTweaksURL: URL {
        documentsURL.appendingPathComponent("Tweaks", isDirectory: true)
    }

    private var modulesURL: URL {
        documentsURL.appendingPathComponent("Modules", isDirectory: true)
    }

    /// 模块库注入清单提供者（Store 注入）：返回某应用应注入的模块文件。
    /// 为 nil 时退回旧行为（扫描 Tweaks 文件夹）。
    var modulesProvider: ((MimicApp) -> [URL])?

    private func guestTweaksURL(for app: MimicApp) -> URL {
        documentsURL.appendingPathComponent("Apps/\(app.id.uuidString)/Tweaks", isDirectory: true)
    }

    // MARK: 签名

    var hasCertificate: Bool { CertificateStore.hasCertificate }

    /// 给客体应用包签名。没有证书时抛 noCertificate，界面据此引导导入。
    /// 容器内运行直接抛 containerMode，不触碰签名 SPI。
    func sign(appBundleAt url: URL) async throws {
        if HostEnvironment.isGuestHosted {
            throw LiveGuestEngineError.containerMode
        }
        guard let cert = CertificateStore.load() else {
            throw LiveGuestEngineError.noCertificate
        }
        let identifier = bundleIdentifier(at: url)
            ?? Bundle.main.bundleIdentifier ?? "com.jonny.mimicstore"
        SignLog.append("开始签名 \(url.lastPathComponent)（标识 \(identifier)）")
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                MimicSigner.signAppBundle(
                    at: url, identityData: cert.data, password: cert.password,
                    identifier: identifier,
                    log: { message in SignLog.append(message) },
                    completion: { success, error in
                        if success {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: error
                                ?? LiveGuestEngineError.signFailed("未知错误"))
                        }
                    })
            }
        } catch {
            SignLog.append("签名失败 \(url.lastPathComponent)：\(error.localizedDescription)")
            throw error
        }
        SignLog.append("签名完成 \(url.lastPathComponent)")
    }

    /// 给模块 dylib 逐个签名（标识用文件名主干）。
    func signFiles(at urls: [URL]) async throws {
        guard let cert = CertificateStore.load() else {
            throw LiveGuestEngineError.noCertificate
        }
        for url in urls {
            let identifier = url.deletingPathExtension().lastPathComponent
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                MimicSigner.signFiles(
                    at: [url], identityData: cert.data, password: cert.password,
                    identifier: identifier,
                    log: { message in SignLog.append(message) },
                    completion: { success, error in
                        if success {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: error
                                ?? LiveGuestEngineError.signFailed("未知错误"))
                        }
                    })
            }
        }
    }

    /// 主可执行文件签名是否已失效（库校验未通过即视为需要重签）。
    func needsSigning(app: MimicApp) -> Bool {
        let executable = bundleURL(for: app).appendingPathComponent(app.executableName)
        guard fm.fileExists(atPath: executable.path) else { return true }
        return !MimicSigner.verifyFile(at: executable)
    }

    /// 启动时逐个校验签名，失效的在有证书时自动重签；全程写签名日志。
    /// 容器内运行跳过：客体签名校验依赖独立安装的签名环境，容器内无意义且有风险。
    func verifyAndRepairSignatures(apps: [MimicApp]) async {
        if HostEnvironment.isGuestHosted {
            SignLog.append("容器内运行，跳过启动签名校验")
            return
        }
        SignLog.append("启动时签名校验：共 \(apps.count) 个应用")
        for app in apps {
            if needsSigning(app: app) {
                SignLog.append("\(app.name)：签名校验未通过")
                if CertificateStore.hasCertificate {
                    do {
                        try await sign(appBundleAt: bundleURL(for: app))
                        SignLog.append("\(app.name)：重签成功")
                    } catch {
                        SignLog.append("\(app.name)：重签失败 \(error.localizedDescription)")
                    }
                } else {
                    SignLog.append("\(app.name)：未导入证书，跳过重签")
                }
            } else {
                SignLog.append("\(app.name)：签名有效")
            }
        }
    }

    private func bundleIdentifier(at bundleURL: URL) -> String? {
        let plistURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any] else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }

    // MARK: 启动

    func isRunning(app: MimicApp) -> Bool {
        runningIDs.contains(app.id)
    }

    /// 启动客体并置于前台。已运行的客体直接切到前台。
    func launch(app: MimicApp) async throws {
        if HostEnvironment.isGuestHosted {
            throw LiveGuestEngineError.containerMode
        }
        if runningIDs.contains(app.id) {
            bringToFront(app: app)
            return
        }

        let bundle = bundleURL(for: app)
        guard fm.fileExists(atPath: bundle.path) else {
            throw LiveGuestEngineError.appBundleMissing(app.name)
        }
        let container = containerURL(for: app)
        for sub in ["", "Documents", "Library", "tmp"] {
            try? fm.createDirectory(
                at: sub.isEmpty ? container : container.appendingPathComponent(sub, isDirectory: true),
                withIntermediateDirectories: true)
        }
        try? fm.createDirectory(at: globalTweaksURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: modulesURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: guestTweaksURL(for: app), withIntermediateDirectories: true)

        // 清掉上次的客体错误信息，避免把旧错误误报成本次的。
        CertificateStore.defaults.removeObject(forKey: CertificateStore.lastLaunchErrorKey)
        lastTerminationMessages[app.id] = nil

        let tweakPaths = await prepareTweaks(for: app)

        let groupID = CertificateStore.groupID
        let groupPath = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID)?.path ?? ""
        let bookmarks = [bundle, container, modulesURL, globalTweaksURL, guestTweaksURL(for: app)]
            .compactMap { bookmark(for: $0) }

        let info: [AnyHashable: Any] = [
            "guestID": app.id.uuidString,
            "guestBundlePath": bundle.path,
            "containerPath": container.path,
            "hostHomePath": NSHomeDirectory(),
            "guestBID": app.bundleIdentifier,
            "guestName": app.name,
            "bookmarks": bookmarks,
            "tweakPaths": tweakPaths,
            "appGroupID": groupID,
            "appGroupPath": groupPath,
            "hostBID": Bundle.main.bundleIdentifier ?? "com.jonny.mimicstore",
        ]

        let pid: NSNumber = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<NSNumber, Error>) in
            launcher.launchGuest(withInfo: info, completion: { pid, error in
                if let pid {
                    continuation.resume(returning: pid)
                } else {
                    continuation.resume(throwing: error
                        ?? LiveGuestEngineError.launchFailed("LiveProcess 没有返回进程号"))
                }
            })
        }

        runningIDs.insert(app.id)
        setActive(app.id)
        SignLog.append("已启动 \(app.name)（pid \(pid.intValue)）")

        // 存活检查：客体引导失败（dlopen 报错等）会在几百毫秒内退出，
        // 此时把客体写进组 defaults 的 MimicLastLaunchError 抛给界面。
        try? await Task.sleep(for: .milliseconds(1500))
        if !runningIDs.contains(app.id) {
            let guestError = CertificateStore.defaults.string(forKey: CertificateStore.lastLaunchErrorKey)
                ?? lastTerminationMessages[app.id]
                ?? "客体进程启动后立即退出，未留下错误信息"
            SignLog.append("\(app.name) 启动后立即退出：\(guestError)")
            throw LiveGuestEngineError.launchFailed(guestError)
        }
    }

    func terminate(app: MimicApp) async throws {
        launcher.terminateGuest(app.id.uuidString)
        runningIDs.remove(app.id)
        if activeGuestID == app.id { activeGuestID = nil }
        SignLog.append("已关闭 \(app.name)")
    }

    /// 把已运行的客体切到前台（其余运行中的客体退到后台）。
    func bringToFront(app: MimicApp) {
        guard runningIDs.contains(app.id) else { return }
        setActive(app.id)
    }

    /// 隐藏当前客体界面，进程保持运行。
    func backgroundActiveGuest() {
        guard let active = activeGuestID else { return }
        launcher.setGuest(active.uuidString, foreground: false)
        activeGuestID = nil
    }

    func hostViewController(for appID: UUID) -> UIViewController? {
        launcher.hostViewController(forGuest: appID.uuidString)
    }

    private func setActive(_ id: UUID) {
        for other in runningIDs where other != id {
            launcher.setGuest(other.uuidString, foreground: false)
        }
        launcher.setGuest(id.uuidString, foreground: true)
        activeGuestID = id
    }

    // MARK: 模块与书签

    /// 收集应注入的模块（模块库注册表优先），未签名的先签名，签不好的跳过并记日志。
    private func prepareTweaks(for app: MimicApp) async -> [String] {
        var candidates: [URL] = []
        if let modulesProvider {
            candidates = modulesProvider(app)
        } else {
            for folder in [globalTweaksURL, guestTweaksURL(for: app)] {
                let contents = (try? fm.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: nil)) ?? []
                candidates += contents.filter { $0.pathExtension.lowercased() == "dylib" }
            }
        }
        var ready: [String] = []
        for tweak in candidates {
            if MimicSigner.verifyFile(at: tweak) {
                ready.append(tweak.path)
                continue
            }
            if CertificateStore.hasCertificate {
                do {
                    try await signFiles(at: [tweak])
                    if MimicSigner.verifyFile(at: tweak) {
                        ready.append(tweak.path)
                        SignLog.append("模块已签名：\(tweak.lastPathComponent)")
                    } else {
                        SignLog.append("模块签名后校验仍未通过，已跳过：\(tweak.lastPathComponent)")
                    }
                } catch {
                    SignLog.append("模块签名失败，已跳过：\(tweak.lastPathComponent)（\(error.localizedDescription)）")
                }
            } else {
                SignLog.append("模块未签名且无证书，已跳过：\(tweak.lastPathComponent)")
            }
        }
        return ready
    }

    /// 给客体进程准备路径书签（0x800 = 适合跨进程解析的书签选项）。
    private func bookmark(for url: URL) -> Data? {
        let options = URL.BookmarkCreationOptions(rawValue: 1 << 11)
        return (try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
    }
}
