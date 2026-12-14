import Foundation

/// LiveProcess 扩展骨架：为后续客体运行时预留的独立进程入口。
/// 桌面预览版暂不承载客体，仅保证扩展点声明与签名结构稳定。
final class LiveProcessExtension: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        context.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
