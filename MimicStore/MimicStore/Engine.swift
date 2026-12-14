import Foundation

/// 客体引擎接口。原型期（0.1.0）只有安装/登记可用；
/// 签名（ZSign）与启动（LiveProcess + LCBootstrap）在第 1 期接入，见 PLAN.md。
protocol GuestEngine {
    /// 给客体应用包签名（第 1 期：ZSign 用宿主证书签名）。
    func sign(appBundleAt url: URL) async throws
    /// 启动客体应用（第 1 期：经 LiveProcess 拉起独立进程）。
    func launch(app: MimicApp) async throws
    /// 关闭客体应用进程（第 1 期）。
    func terminate(app: MimicApp) async throws
    /// 客体是否正在运行（第 1 期）。
    func isRunning(app: MimicApp) -> Bool
}

enum GuestEngineError: Error, LocalizedError {
    case notImplementedYet(String)

    var errorDescription: String? {
        switch self {
        case .notImplementedYet(let what):
            return "\(what)尚未接通：客体运行时（LiveProcess + 签名）是 MimicStore 第 1 期的工作，当前版本先把安装面板跑通。"
        }
    }
}

/// 原型期引擎：接口齐备，签名/启动为明确标记的待接入点。
final class PrototypeGuestEngine: GuestEngine {
    // TODO(第1期): 接入 ZSign —— 用宿主证书对客体可执行文件、框架、扩展逐个签名，
    // 并处理 LC 的 guest hooks 所需的 Mach-O 修补（参考 LCBootstrap 的准备流程）。
    func sign(appBundleAt url: URL) async throws {
        // 原型期不签名：客体包原样落盘，等待第 1 期签名管线。
    }

    // TODO(第1期): 接入 LiveProcess —— 经 NSExtension 拉起客体进程，
    // 通过 extension context 传 appInfo（selected/selectedContainer/lcHomePath），
    // 由 LiveContainerMain 完成 dyld 加载与 hooks 安装。
    func launch(app: MimicApp) async throws {
        throw GuestEngineError.notImplementedYet("打开应用")
    }

    func terminate(app: MimicApp) async throws {
        throw GuestEngineError.notImplementedYet("关闭应用")
    }

    func isRunning(app: MimicApp) -> Bool { false }
}
