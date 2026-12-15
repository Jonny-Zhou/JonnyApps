import SwiftUI
import PhotosUI

// 桌面（0.3.18）：壁纸、分页桌面、页点/搜索胶囊、悬浮 Dock、
// iOS 式应用打开/关闭缩放动画（圆角随缩放插值到屏幕圆角）。
// 0.3.18：缩放卡片改由 UIKit 覆盖层直接挂 key window 并逐帧设置
// frame/cornerRadius，落定硬吸附到 window.bounds，不再经 SwiftUI
// GeometryReader/position 布局。0.3.15–0.3.17 三轮截图量测显示卡片
// 几何都落在弹簧中途（q≈0.86–0.92）：帧与弹簧进度线性绑定时边缘
// 在中段爬行、内容却已淡入，看起来像落定后仍留左侧条；SwiftUI
// 布局层又无法给出可核对的落定保证。UIKit 路线：帧走领先曲线
// （指数 4.5，边缘在进度约 0.7 时贴满），图标 morph 指数 3.0；
// 图标起点帧由图标探针视图 convert 到窗口坐标；落定日志记录
// window.bounds、卡片帧与四边差值，并带版本号。
// 重置布局改为系统应用在前、其余按名称排序并逐页填满；减号徽章
// 改为 iOS 系统同款（近白色圆压图标左上角、深色减号、柔和阴影）。
// 桌面操作遵循 iOS、实现参照 ZC：长按图标出菜单（编辑屏幕进编辑模式）、
// 长按空白进编辑模式；编辑模式内按住图标拾起拖拽，图标实时让位（reflow），
// 边缘停留翻页，减号徽章移除，顶栏双胶囊 + 状态栏隐藏。
// 文件夹功能已移除（Jonny 2026-12-15：bug 太多）；拖过其他图标只做让位。
// 布局参数沿用 ZC 实测表（HomePhoneLayout / HomeMetrics）。

// MARK: - iOS 式应用打开/关闭缩放动画参数

enum AppZoomAnimation {
    /// 打开/关闭弹簧参数（UIKit 积分器与 SwiftUI 旧参数一致）。
    static let openResponse: CGFloat = 0.42
    static let openDamping: CGFloat = 0.86
    static let closeResponse: CGFloat = 0.40
    static let closeDamping: CGFloat = 0.88
    static let desktopScale: CGFloat = 0.95
    static let desktopDim: Double = 0.28
    static let windowIconSize: CGFloat = 88
    static let iconCenterYOffset: CGFloat = -45
    static let contentFadeStart: CGFloat = 0.45
    static let contentFadeEnd: CGFloat = 0.85
    static let dragCloseDistance: CGFloat = 320
    /// 图标圆角比例（与图标渲染一致：0.2237 × 边长，连续曲率）。
    static let iconCornerRatio: CGFloat = 0.2237
    /// 卡片帧领先曲线指数：边缘在弹簧进度约 0.7 时贴满屏幕，
    /// 内容淡入完成前桌面条已消失（iOS 同款节奏）。
    static let frameExponent: CGFloat = 4.5
    /// 图标 morph 曲线指数：图标中心/尺寸的旅行节奏。
    static let iconExponent: CGFloat = 3.0

    /// 领先曲线：q(0)=0、q(1)=1 且全程领先 p；p 接近 1 时直接
    /// 吸附到 1，保证落定后窗口严丝合缝全屏。
    static func frameProgress(_ p: CGFloat, exponent: CGFloat) -> CGFloat {
        let clamped = min(max(p, 0), 1)
        if clamped >= 0.999 { return 1 }
        return 1 - pow(1 - clamped, exponent)
    }

    static func fade(_ p: CGFloat, from: CGFloat, to: CGFloat) -> Double {
        Double(min(max((p - from) / (to - from), 0), 1))
    }

    /// 物理屏幕 bounds，仅作日志对照。正式目标帧是 key window 的
    /// bounds，由 ZoomOverlayController 直接设置卡片 frame。
    static var screenBounds: CGRect { UIScreen.main.bounds }

    /// 设备屏幕圆角半径（全屏窗口的落点圆角，iOS 同款）。
    /// 读 UIScreen 的实际值，读不到时回退到刘海/灵动岛机型常见值。
    static let screenCornerRadius: CGFloat = {
        let screen = UIScreen.main
        let key = "_displayCornerRadius"
        if screen.responds(to: NSSelectorFromString(key)),
           let value = screen.value(forKey: key) as? CGFloat, value > 0 {
            return value
        }
        return 55
    }()
}

// MARK: - 图标探针（缩放起点帧：图标视图 → 窗口坐标）

/// 图标探针视图注册表：每个图标格背景里挂一个透明 UIView，
/// 打开应用时以 convert(_:to:) 把图标 bounds 换算到窗口坐标，
/// 起点帧精确且不依赖 SwiftUI 布局坐标系。
final class ZoomIconProbeStore {
    private final class WeakView { weak var view: UIView? }
    private var views: [String: WeakView] = [:]

    func register(_ view: UIView, for itemID: String) {
        let box = WeakView()
        box.view = view
        views[itemID] = box
    }

    func view(for itemID: String) -> UIView? { views[itemID]?.view }

    /// 图标在窗口坐标系中的帧；探针不在窗口层级时返回 nil。
    func windowFrame(for itemID: String) -> CGRect? {
        guard let view = view(for: itemID), view.window != nil else { return nil }
        return view.convert(view.bounds, to: nil)
    }

    /// 把根坐标系（rootSpace）中的矩形换算到窗口坐标系（搜索胶囊等兜底用）。
    func windowFrame(fromRootRect rect: CGRect) -> CGRect? {
        guard let root = view(for: "__root__"), root.window != nil else { return nil }
        return root.convert(rect, to: nil)
    }
}

struct ZoomIconProbe: UIViewRepresentable {
    let itemID: String
    let store: ZoomIconProbeStore

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        store.register(view, for: itemID)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        store.register(view, for: itemID)
    }
}

// MARK: - UIKit 缩放覆盖层（卡片 frame 由窗口层直接驱动）

/// 应用打开/关闭缩放的 UIKit 控制器：卡片挂在 key window 的
/// 全屏容器里，逐帧直接设置 frame 与 layer.cornerRadius，
/// 落定时硬吸附到 window.bounds。桌面缩放/变暗由 SwiftUI 读
/// progress 同步。内容（设置/占位窗口）与 morph 图标用
/// UIHostingController 承载，帧同样由本控制器设置。
final class ZoomOverlayController: NSObject, ObservableObject {
    /// 弹簧进度 0…1（桌面缩放/变暗/图标淡出同步用）。
    @Published private(set) var progress: CGFloat = 0
    let iconProbes = ZoomIconProbeStore()

    private var window: UIWindow?
    private var container: ZoomContainerView?
    private var card: UIView?
    private var contentHost: UIHostingController<AnyView>?
    private var iconHost: UIHostingController<AnyView>?
    private var panRecognizer: UIPanGestureRecognizer?
    private var displayLink: CADisplayLink?

    private var app: TestApp?
    private var store: DesktopStore?
    private var sourceFrame: CGRect = .zero
    private var zoomEnabled = true
    private var dark = false
    private var onCloseRequest: (() -> Void)?
    private var onClosed: (() -> Void)?

    private enum AnimKind { case spring, fade(duration: CGFloat) }
    private var animKind: AnimKind = .spring
    private var animStartTime: CFTimeInterval = 0
    private var animFrom: CGFloat = 0
    private var animTo: CGFloat = 1
    private var animVelocity: CGFloat = 0
    private var animResponse: CGFloat = AppZoomAnimation.openResponse
    private var animDamping: CGFloat = AppZoomAnimation.openDamping
    private var animating = false
    private var settled = false
    private var closing = false
    private var lastP: CGFloat = 0
    private var lastVelocity: CGFloat = 0

    private var panStartP: CGFloat = 1
    private var panDecided = false
    private weak var panScrollView: UIScrollView?

    private final class ZoomContainerView: UIView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }

    // MARK: 打开 / 关闭

    func open(app: TestApp, itemID: String?, fallbackRootRect: CGRect?, fallbackIconSize: CGFloat,
              zoomEnabled: Bool, dark: Bool, store: DesktopStore,
              onCloseRequest: @escaping () -> Void, onClosed: @escaping () -> Void) {
        guard self.app == nil else { return }
        guard let window = Self.keyWindow() else { onClosed(); return }
        self.app = app
        self.store = store
        self.zoomEnabled = zoomEnabled
        self.dark = dark
        self.onCloseRequest = onCloseRequest
        self.onClosed = onClosed
        self.window = window
        settled = false
        closing = false

        sourceFrame = resolveSourceFrame(itemID: itemID, fallbackRootRect: fallbackRootRect,
                                         fallbackIconSize: fallbackIconSize, window: window)

        let container = ZoomContainerView(frame: window.bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.backgroundColor = .clear
        container.onLayout = { [weak self] in self?.containerDidLayout() }
        window.addSubview(container)
        self.container = container

        let card = UIView()
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        card.backgroundColor = dark ? .black : .white
        container.addSubview(card)
        self.card = card

        let rootVC = window.rootViewController
        let content = UIHostingController(rootView: makeContent())
        content.view.backgroundColor = .clear
        rootVC?.addChild(content)
        card.addSubview(content.view)
        content.didMove(toParent: rootVC)
        contentHost = content

        if zoomEnabled {
            let icon = UIHostingController(rootView: AnyView(TestAppIcon(app: app, size: AppZoomAnimation.windowIconSize)))
            icon.view.backgroundColor = .clear
            icon.view.isUserInteractionEnabled = false
            rootVC?.addChild(icon)
            container.addSubview(icon.view)
            icon.didMove(toParent: rootVC)
            iconHost = icon
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        container.addGestureRecognizer(pan)
        panRecognizer = pan

        MimicDragLog.write(
            "zoom open app=\(app.id) ver=\(MimicDragLog.appVersion) "
            + "source(window)=\(Self.rectText(sourceFrame)) "
            + "windowBounds=\(Self.rectText(window.bounds)) "
            + "corner=\(String(format: "%.1f", AppZoomAnimation.screenCornerRadius)) "
            + "zoomEnabled=\(zoomEnabled)"
        )
        lastP = 0
        progress = 0
        apply(0)
        if zoomEnabled {
            animate(to: 1, velocity: 0, response: AppZoomAnimation.openResponse, damping: AppZoomAnimation.openDamping)
        } else {
            animateFade(to: 1, duration: 0.2)
        }
    }

    func close() {
        guard app != nil, !closing else { return }
        closing = true
        settled = false
        if zoomEnabled {
            animate(to: 0, velocity: lastVelocity, response: AppZoomAnimation.closeResponse, damping: AppZoomAnimation.closeDamping)
        } else {
            animateFade(to: 0, duration: 0.18)
        }
    }

    func setDark(_ dark: Bool) {
        guard self.dark != dark else { return }
        self.dark = dark
        guard app != nil else { return }
        card?.backgroundColor = dark ? .black : .white
        contentHost?.rootView = makeContent()
    }

    private func makeContent() -> AnyView {
        guard let app, let store else { return AnyView(EmptyView()) }
        let scheme: ColorScheme = dark ? .dark : .light
        if app.id == "settings" {
            return AnyView(SettingsView(store: store).environment(\.colorScheme, scheme))
        }
        return AnyView(
            TestAppWindowContent(app: app, onClose: { [weak self] in self?.onCloseRequest?() })
                .environment(\.colorScheme, scheme)
        )
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) { return key }
        }
        return scenes.first?.windows.first
    }

    private func resolveSourceFrame(itemID: String?, fallbackRootRect: CGRect?,
                                    fallbackIconSize: CGFloat, window: UIWindow) -> CGRect {
        if let itemID, let frame = iconProbes.windowFrame(for: itemID) { return frame }
        if let fallbackRootRect, let frame = iconProbes.windowFrame(fromRootRect: fallbackRootRect) { return frame }
        let b = window.bounds
        return CGRect(x: b.midX - fallbackIconSize / 2, y: b.midY - fallbackIconSize / 2,
                      width: fallbackIconSize, height: fallbackIconSize)
    }

    // MARK: 逐帧应用

    private func apply(_ p: CGFloat) {
        guard let container, let card, let app else { return }
        lastP = p
        let bounds = container.bounds
        let isSettings = app.id == "settings"
        if zoomEnabled {
            let qf = AppZoomAnimation.frameProgress(p, exponent: AppZoomAnimation.frameExponent)
            let qi = AppZoomAnimation.frameProgress(p, exponent: AppZoomAnimation.iconExponent)
            var frame = Self.lerpRect(sourceFrame, bounds, qf)
            var radius = Self.lerp(sourceFrame.width * AppZoomAnimation.iconCornerRatio,
                                   AppZoomAnimation.screenCornerRadius, qf)
            if settled {
                frame = bounds
                radius = AppZoomAnimation.screenCornerRadius
            }
            card.frame = frame
            card.layer.cornerRadius = radius
            card.alpha = 1
            if let contentView = contentHost?.view {
                contentView.frame = CGRect(x: bounds.minX - frame.minX, y: bounds.minY - frame.minY,
                                           width: bounds.width, height: bounds.height)
                contentView.alpha = AppZoomAnimation.fade(p, from: AppZoomAnimation.contentFadeStart,
                                                          to: AppZoomAnimation.contentFadeEnd)
                contentView.isUserInteractionEnabled = p > 0.85
            }
            if let iconView = iconHost?.view {
                let finalCenter = CGPoint(x: bounds.midX,
                                          y: isSettings ? bounds.midY : bounds.midY + AppZoomAnimation.iconCenterYOffset)
                let center = CGPoint(x: Self.lerp(sourceFrame.midX, finalCenter.x, qi),
                                     y: Self.lerp(sourceFrame.midY, finalCenter.y, qi))
                let size = Self.lerp(sourceFrame.width,
                                     isSettings ? 120 : AppZoomAnimation.windowIconSize, qi)
                iconHost?.rootView = AnyView(TestAppIcon(app: app, size: size))
                iconView.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
                iconView.alpha = isSettings ? 1 - AppZoomAnimation.fade(p, from: 0.4, to: 0.75) : 1
            }
        } else {
            card.frame = bounds
            card.layer.cornerRadius = AppZoomAnimation.screenCornerRadius
            card.alpha = min(max(p, 0), 1)
            if let contentView = contentHost?.view {
                contentView.frame = bounds
                contentView.alpha = 1
                contentView.isUserInteractionEnabled = p > 0.85
            }
        }
    }

    private func containerDidLayout() {
        guard app != nil else { return }
        // 落定后容器尺寸变化（旋转等）时硬吸附；动画中按当前进度重排。
        apply(lastP)
    }

    // MARK: 动画驱动（CADisplayLink + 阻尼弹簧积分）

    private func animate(to target: CGFloat, velocity: CGFloat, response: CGFloat, damping: CGFloat) {
        animKind = .spring
        animFrom = lastP
        animTo = target
        animVelocity = velocity
        animResponse = response
        animDamping = damping
        animStartTime = CACurrentMediaTime()
        animating = true
        startLink()
    }

    private func animateFade(to target: CGFloat, duration: CGFloat) {
        animKind = .fade(duration: duration)
        animFrom = lastP
        animTo = target
        animVelocity = 0
        animStartTime = CACurrentMediaTime()
        animating = true
        startLink()
    }

    private func startLink() {
        displayLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
        animating = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = CGFloat(link.timestamp - animStartTime)
        let p: CGFloat
        let v: CGFloat
        switch animKind {
        case .spring:
            let state = springState(at: t)
            p = state.p
            v = state.v
        case .fade(let duration):
            let u = min(max(t / duration, 0), 1)
            let eased = u * u * (3 - 2 * u)
            p = animFrom + (animTo - animFrom) * eased
            v = (animTo - animFrom) * (6 * u * (1 - u)) / duration
        }
        lastVelocity = v
        progress = min(max(p, 0), 1)
        apply(p)
        let done: Bool
        switch animKind {
        case .spring:
            done = (t > 0.12 && abs(p - animTo) < 0.0015 && abs(v) < 0.02) || t > 1.5
        case .fade(let duration):
            done = t >= duration
        }
        if done { finishAnimation() }
    }

    private func springState(at t: CGFloat) -> (p: CGFloat, v: CGFloat) {
        let omega = 2 * CGFloat.pi / animResponse
        let zeta = animDamping
        let omegaD = omega * sqrt(max(0.0001, 1 - zeta * zeta))
        let a = animFrom - animTo
        let b = (animVelocity + zeta * omega * a) / omegaD
        let decay = exp(-zeta * omega * t)
        let cosT = cos(omegaD * t)
        let sinT = sin(omegaD * t)
        let p = animTo + decay * (a * cosT + b * sinT)
        let v = decay * (-zeta * omega * (a * cosT + b * sinT) + (-a * omegaD * sinT + b * omegaD * cosT))
        return (p, v)
    }

    private func finishAnimation() {
        stopLink()
        progress = animTo
        if animTo == 1 {
            // 硬保证：同一 runloop 内把卡片帧钉到 window.bounds。
            settled = true
            apply(1)
            logSettled()
        } else {
            teardown()
            onClosed?()
        }
    }

    private func teardown() {
        stopLink()
        for host in [contentHost, iconHost] {
            host?.willMove(toParent: nil)
            host?.view.removeFromSuperview()
            host?.removeFromParent()
        }
        contentHost = nil
        iconHost = nil
        container?.removeFromSuperview()
        container = nil
        card = nil
        panRecognizer = nil
        window = nil
        app = nil
        store = nil
        onCloseRequest = nil
        onClosed = nil
        settled = false
        closing = false
        lastP = 0
        lastVelocity = 0
        progress = 0
    }

    /// 落定几何日志：卡片帧换算到窗口坐标与 window.bounds 逐边对差，
    /// 四边全 0 即贴齐；带版本号可确认日志出自哪一版。
    private func logSettled() {
        guard let card, let window, let app else { return }
        let cardInWindow = card.convert(card.bounds, to: nil)
        let wb = window.bounds
        let deltas = String(
            format: "L%.1f R%.1f T%.1f B%.1f",
            cardInWindow.minX - wb.minX, wb.maxX - cardInWindow.maxX,
            cardInWindow.minY - wb.minY, wb.maxY - cardInWindow.maxY
        )
        MimicDragLog.write(
            "zoom settled app=\(app.id) ver=\(MimicDragLog.appVersion) "
            + "windowBounds=\(Self.rectText(wb)) cardFrame=\(Self.rectText(cardInWindow)) "
            + "edgeDeltas=\(deltas) radius=\(String(format: "%.1f", card.layer.cornerRadius))"
        )
    }

    // MARK: 上滑关闭手势

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard zoomEnabled, app != nil, let container else { return }
        let translation = recognizer.translation(in: container)
        switch recognizer.state {
        case .began:
            panStartP = lastP
            panDecided = false
        case .changed:
            if !panDecided {
                if translation.y < -2 {
                    // 触摸落在可继续滚动的滚动视图上时让给滚动（设置页列表）。
                    if let scrollView = panScrollView,
                       scrollView.contentOffset.y < scrollView.contentSize.height - scrollView.bounds.height
                           + scrollView.adjustedContentInset.bottom - 1 {
                        recognizer.isEnabled = false
                        recognizer.isEnabled = true
                        return
                    }
                    panDecided = true
                    stopLink()
                    settled = false
                } else {
                    return
                }
            }
            let p = min(max(panStartP + translation.y / AppZoomAnimation.dragCloseDistance, 0), 1)
            lastVelocity = recognizer.velocity(in: container).y / AppZoomAnimation.dragCloseDistance
            progress = p
            apply(p)
        case .ended, .cancelled:
            guard panDecided else { return }
            let velocityY = recognizer.velocity(in: container).y
            let predicted = translation.y + velocityY * 0.25
            if translation.y < -70 || predicted < -140 {
                closing = true
                animate(to: 0, velocity: velocityY / AppZoomAnimation.dragCloseDistance,
                        response: AppZoomAnimation.closeResponse, damping: AppZoomAnimation.closeDamping)
            } else {
                animate(to: 1, velocity: velocityY / AppZoomAnimation.dragCloseDistance,
                        response: AppZoomAnimation.openResponse, damping: AppZoomAnimation.openDamping)
            }
        default:
            break
        }
    }

    // MARK: 工具

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    private static func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t),
               width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
    }

    private static func rectText(_ rect: CGRect?) -> String {
        guard let rect else { return "nil" }
        return String(format: "(%.0f,%.0f,%.0fx%.0f)", rect.minX, rect.minY, rect.width, rect.height)
    }
}

extension ZoomOverlayController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        panScrollView = nil
        while let current = view {
            if let scrollView = current as? UIScrollView {
                panScrollView = scrollView
                break
            }
            view = current.superview
        }
        return true
    }
}

// MARK: - 编辑/拖拽参数（ZC HomeDesign 同款数值）

enum EditDesign {
    /// 编辑模式内按住多久拾起图标。
    static let pickUpDelay = 0.15
    /// 拾起后手指移动超过此距离算拖动。
    static let tapSlop = 10.0
    /// 拾起图标的放大倍数。
    static let liftedScale = 1.12
    /// 图标让位动画与延迟。
    static let reflow = Animation.spring(duration: 0.35, bounce: 0.12)
    static let reflowDelay: TimeInterval = 0.11
    /// 落点飞行动画。
    static let drop = Animation.spring(duration: 0.4, bounce: 0.12)
    /// 边缘翻页：距边距离与停留时长（持续停留则连续翻页）。
    static let pageTurnEdge = 28.0
    static let pageTurnDelay: TimeInterval = 0.55
    /// 编辑模式进出动画。
    static let modeChange = Animation.spring(duration: 0.3)
    /// 长按菜单关闭后进编辑模式的等待（避免菜单预览下图标先抖起来）。
    static let menuCloseDelay: TimeInterval = 0.4
    /// 减号徽章（iOS 系统同款，Jonny 真机参考图实测：68pt 图标上
    /// 直径约 27pt、圆心正压图标左上角点、近白色圆 + 深色减号 +
    /// 柔和阴影）。直径按图标边长比例缩放。
    static let minusBadgeDiameterRatio = 0.41
    static let minimumTouchSize = 44.0
    // 抖动（SpringBoard 参数）
    static let jiggleTilt = 0.03
    static let jiggleShift = 0.4
    static let jiggleTiltDuration = 0.128
    static let jiggleShiftXDuration = 0.134
    static let jiggleShiftYDuration = 0.142
    static let jiggleSettle = Animation.easeOut(duration: 0.3)
}

// MARK: - 拖拽面包屑日志（Documents/MimicDrag.log，真机异常时可定位）

enum MimicDragLog {
    /// 当前构建版本（日志头与缩放日志带此串，可确认日志出自哪一版）。
    static let appVersion: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }()

    private static var headerWritten = false

    static func write(_ message: String) {
        if !headerWritten {
            headerWritten = true
            append("== MimicStore \(appVersion) launch ==")
        }
        append(message)
    }

    private static func append(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MimicDrag.log"),
              let data = line.data(using: .utf8) else { return }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.intValue, size > 256_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - 帧上报（缩放动画起终点）

struct IconFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// MARK: - iPhone 主屏幕实测布局（与 ZC HomePhoneLayout 同表）

struct PhoneLayout {
    let iconSize: Double
    let sideInset: Double
    let firstRowTop: Double
    let rowPitch: Double
    let dockInset: Double
    let dockHeight: Double
    let dockPitch: Double
    let pillAboveDock: Double
    let dockCornerAdjustment: Double
    let displayCornerRadius: Double

    func columnPitch(screenWidth: Double) -> Double {
        (screenWidth - sideInset * 2 - iconSize) / 3
    }

    func dockCornerRadius(scale: Double) -> Double {
        guard dockInset > 0 else { return 0 }
        let aroundIcons = iconSize * 0.26 + sideInset - dockInset
        let aroundScreen = displayCornerRadius - dockInset
        let radius = max(aroundIcons, aroundScreen) + dockCornerAdjustment
        return scale > 0 ? (radius * scale).rounded() / scale : radius
    }

    static func portrait(_ size: CGSize) -> PhoneLayout {
        let width = Double(min(size.width, size.height))
        let height = Double(max(size.width, size.height))
        if let m = measured.first(where: { abs($0.width - width) < 0.5 && abs($0.height - height) < 0.5 }) {
            return m.layout
        }
        let nearest = measured.min { abs($0.width - width) < abs($1.width - width) }!
        let across = width / nearest.width
        let down = height / nearest.height
        let l = nearest.layout
        return PhoneLayout(
            iconSize: l.iconSize * min(across, down),
            sideInset: l.sideInset * across,
            firstRowTop: l.firstRowTop * down,
            rowPitch: l.rowPitch * down,
            dockInset: l.dockInset * across,
            dockHeight: l.dockHeight * min(across, down),
            dockPitch: l.dockPitch * across,
            pillAboveDock: l.pillAboveDock * down,
            dockCornerAdjustment: l.dockCornerAdjustment,
            displayCornerRadius: l.displayCornerRadius
        )
    }

    private static let measured: [(width: Double, height: Double, layout: PhoneLayout)] = [
        (375, 667, PhoneLayout(iconSize: 60, sideInset: 28, firstRowTop: 30, rowPitch: 86,
                               dockInset: 0, dockHeight: 92, dockPitch: 86, pillAboveDock: 14,
                               dockCornerAdjustment: 0, displayCornerRadius: 0)),
        (375, 812, PhoneLayout(iconSize: 64, sideInset: 24.67, firstRowTop: 67, rowPitch: 95,
                               dockInset: 10, dockHeight: 93.33, dockPitch: 87, pillAboveDock: 27.5,
                               dockCornerAdjustment: 0, displayCornerRadius: 39)),
        (390, 844, PhoneLayout(iconSize: 64, sideInset: 28, firstRowTop: 67, rowPitch: 98,
                               dockInset: 12, dockHeight: 96, dockPitch: 90, pillAboveDock: 32.83,
                               dockCornerAdjustment: 0, displayCornerRadius: 47.33)),
        (393, 852, PhoneLayout(iconSize: 64, sideInset: 28.17, firstRowTop: 80, rowPitch: 98.67,
                               dockInset: 12, dockHeight: 109.33, dockPitch: 86.33, pillAboveDock: 33,
                               dockCornerAdjustment: -2, displayCornerRadius: 55)),
        (402, 874, PhoneLayout(iconSize: 64, sideInset: 30.17, firstRowTop: 90, rowPitch: 100.33,
                               dockInset: 17, dockHeight: 103.33, dockPitch: 88, pillAboveDock: 35,
                               dockCornerAdjustment: -6, displayCornerRadius: 62)),
        (414, 896, PhoneLayout(iconSize: 64, sideInset: 33, firstRowTop: 70, rowPitch: 102.5,
                               dockInset: 12, dockHeight: 106, dockPitch: 94.5, pillAboveDock: 33.75,
                               dockCornerAdjustment: 0, displayCornerRadius: 41.5)),
        (420, 912, PhoneLayout(iconSize: 68, sideInset: 30.67, firstRowTop: 96, rowPitch: 104.67,
                               dockInset: 17, dockHeight: 108.67, dockPitch: 92.33, pillAboveDock: 35,
                               dockCornerAdjustment: -6, displayCornerRadius: 62)),
        (428, 926, PhoneLayout(iconSize: 68, sideInset: 32.17, firstRowTop: 72, rowPitch: 106.33,
                               dockInset: 14, dockHeight: 104.67, dockPitch: 98.33, pillAboveDock: 40.17,
                               dockCornerAdjustment: 0, displayCornerRadius: 53.33)),
        (430, 932, PhoneLayout(iconSize: 68, sideInset: 33, firstRowTop: 84, rowPitch: 106.67,
                               dockInset: 14, dockHeight: 106, dockPitch: 98.67, pillAboveDock: 40.17,
                               dockCornerAdjustment: 0, displayCornerRadius: 55)),
        (440, 956, PhoneLayout(iconSize: 68, sideInset: 35, firstRowTop: 94, rowPitch: 108.67,
                               dockInset: 17, dockHeight: 117.33, dockPitch: 96, pillAboveDock: 43,
                               dockCornerAdjustment: -6, displayCornerRadius: 62)),
    ]
}

// MARK: - 桌面度量（ZC HomeMetrics 的 iPhone 竖屏路径，精简版）

struct HomeLayout {
    let size: CGSize
    let iconSize: Double
    let pitch: CGSize
    let firstIconCenter: CGPoint
    let dockFrame: CGRect
    let dockPitch: Double
    let dockCornerRadius: Double
    let isDockFlush: Bool
    let pillCenter: CGPoint
    /// 编辑模式顶栏（ZC HomeMetrics 同款）：胶囊中心纵坐标、左右边距、胶囊尺寸。
    let editControlsCenterY: Double
    let editControlsInset: Double
    let editCapsuleSize: CGSize

    init(size: CGSize, safeArea: EdgeInsets) {
        self.size = size
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let portrait = size.height >= size.width
        isDockFlush = isPhone && portrait && safeArea.bottom == 0
        if isPhone && portrait {
            let layout = PhoneLayout.portrait(size)
            iconSize = layout.iconSize
            pitch = CGSize(width: layout.columnPitch(screenWidth: size.width), height: layout.rowPitch)
            firstIconCenter = CGPoint(x: layout.sideInset + iconSize / 2, y: layout.firstRowTop + iconSize / 2)
            dockFrame = CGRect(
                x: layout.dockInset,
                y: size.height - layout.dockInset - layout.dockHeight,
                width: size.width - layout.dockInset * 2,
                height: layout.dockHeight
            )
            dockCornerRadius = isDockFlush ? 0 : layout.dockCornerRadius(scale: Double(UIScreen.main.scale))
            dockPitch = layout.dockPitch
            pillCenter = CGPoint(x: size.width / 2, y: dockFrame.minY - layout.pillAboveDock)
            editCapsuleSize = CGSize(width: 66, height: 28)
            editControlsCenterY = max(safeArea.top * 0.53, editCapsuleSize.height / 2 + 4)
            editControlsInset = max(size.width * (39.0 / 402.0), 16)
        } else {
            let dockHeight = 107.0
            let dockBottom = 8.0
            dockFrame = CGRect(x: 8, y: size.height - dockBottom - dockHeight, width: size.width - 16, height: dockHeight)
            dockCornerRadius = 32
            dockPitch = 98.67
            pillCenter = CGPoint(x: size.width / 2, y: dockFrame.minY - 30)
            let top = max(safeArea.top, 20) + 24.8
            let bottom = pillCenter.y - 15 - 4
            let left = max(safeArea.leading, 24)
            let right = size.width - max(safeArea.trailing, 24)
            let pitchW = (right - left) / Double(DesktopMetrics.columns)
            let pitchH = (bottom - top) / Double(DesktopMetrics.rows)
            pitch = CGSize(width: pitchW, height: pitchH)
            iconSize = max(min(68, pitchH - 19.3 - 12, pitchW - 16), 20)
            firstIconCenter = CGPoint(x: left + pitchW / 2, y: top + (pitchH - iconSize - 19.3) / 2 + iconSize / 2)
            editCapsuleSize = CGSize(width: 59.5, height: 25.5)
            editControlsCenterY = 16 + editCapsuleSize.height / 2
            editControlsInset = max(safeArea.leading, safeArea.trailing) + 16
        }
    }

    func slotCenter(page: Int, slot: Int) -> CGPoint {
        let column = slot % DesktopMetrics.columns
        let row = slot / DesktopMetrics.columns
        return CGPoint(
            x: firstIconCenter.x + Double(column) * pitch.width,
            y: firstIconCenter.y + Double(row) * pitch.height
        )
    }

    /// 某格图标的帧（图标本体，不含下方名称）。
    func iconFrame(slot: Int) -> CGRect {
        let center = slotCenter(page: 0, slot: slot)
        return CGRect(
            x: center.x - iconSize / 2,
            y: center.y - iconSize / 2,
            width: iconSize, height: iconSize
        )
    }

    /// Dock 图标中心：按实际个数居中排布（iOS Dock 无空隙）。
    func dockIconCenter(index: Int, count: Int) -> CGPoint {
        CGPoint(
            x: dockFrame.midX + (Double(index) - Double(max(count, 1) - 1) / 2) * dockPitch,
            y: dockFrame.midY
        )
    }

    func center(of target: DropTarget, dockCount: Int) -> CGPoint {
        switch target {
        case .dock(let i): return dockIconCenter(index: i, count: dockCount)
        case .page(let p, let s): return slotCenter(page: p, slot: s)
        }
    }
}

// MARK: - 拖拽状态（ZC HomeDrag 同构）

struct DragState {
    var item: DesktopItem
    var source: DragSource
    /// 手指到图标中心的偏移，拾起时图标不跳到指尖下。
    var grabOffset: CGSize
    /// 拾起图标当前中心（跟随手指）。
    var center: CGPoint
    /// 当前落点（预览已让位到此）。
    var target: DropTarget?
    /// 当前预览布局。
    var preview: DesktopStore.LayoutPreview
    /// 手指是否移动超过点按容差。
    var hasMoved = false
    /// 第二根手指点按加入的图标（iOS 多选拖拽）。
    var extras: [DesktopItem] = []
    /// 落点飞行中。
    var isDropping = false

    var items: [DesktopItem] { [item] + extras }
}

// MARK: - 桌面

struct DesktopView: View {
    @StateObject private var store = DesktopStore()
    @State private var currentPage: Int? = 0
    @State private var openedApp: TestApp?
    @State private var iconFrames: [String: CGRect] = [:]
    /// UIKit 缩放覆盖层控制器（卡片帧由窗口层直接驱动）。
    @StateObject private var zoomController = ZoomOverlayController()
    @State private var editing = false
    @State private var drag: DragState?
    @State private var pendingTarget: DropTarget?
    @State private var pendingRemoval: DesktopItem?
    @State private var reflowWork: DispatchWorkItem?
    @State private var pageTurnWork: DispatchWorkItem?
    @State private var pageTurnDirection = 0
    @State private var dropWatchdog: DispatchWorkItem?
    @State private var dragEndedAt = Date.distantPast
    @State private var wallpaperPickerItem: PhotosPickerItem?
    @State private var showWallpaperPicker = false
    @State private var showResetLayoutConfirm = false
    @Environment(\.colorScheme) private var colorScheme

    static let rootSpace = "DesktopRoot"

    /// 正在显示的布局：拖动中为预览（图标已让位），否则为已提交布局。
    private var shown: DesktopStore.LayoutPreview {
        drag?.preview ?? store.currentPreview
    }

    private var shownPageCount: Int { max(shown.pages.count, 1) }

    var body: some View {
        // 根层单个 GeometryReader 并在最外层 ignoresSafeArea：
        // geo.size 即窗口尺寸、geo.safeAreaInsets 为真实安全区。
        // 0.3.16 的双层 GeometryReader（外层尊重安全区）使内层
        // ignoresSafeArea 只能在安全区提案内展开，覆盖层容器因此
        // 不是可靠的全屏层，缩放落定帧四边内缩。
        GeometryReader { geo in
            let layout = HomeLayout(size: geo.size, safeArea: geo.safeAreaInsets)
            // 布局坐标系在 rootSpace 中的原点（ZStack 铺满 geo，
            // 正常为零）；图标帧与缩放起终帧统一在 rootSpace 换算。
            let layoutOrigin = geo.frame(in: .named(Self.rootSpace)).origin
            ZStack {
                Color.clear
                desktopGroup(layout, layoutOrigin: layoutOrigin)
                Color.black.opacity(desktopDimOpacity)
                    .allowsHitTesting(false)
                if editing {
                    editControls(layout)
                        .zIndex(28)
                        .transition(.opacity)
                }
                if let drag {
                    liftedIcon(drag, layout)
                        .zIndex(30)
                }
            }
            .coordinateSpace(.named(Self.rootSpace))
            .background { ZoomIconProbe(itemID: "__root__", store: zoomController.iconProbes) }
            .onPreferenceChange(IconFramePreferenceKey.self) { iconFrames = $0 }
            .onChange(of: colorScheme) { _, scheme in zoomController.setDark(scheme == .dark) }
            .onChange(of: shownPageCount) { _, count in
                if let page = currentPage, page >= count { currentPage = count - 1 }
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(store.appearanceMode.colorScheme)
        .modifier(StatusBarSchemeModifier(dark: openedApp == nil || colorScheme == .dark))
        // 与 ZC 一致：编辑模式的胶囊占状态栏的位置，状态栏隐藏。
        // statusBarHidden 全版本有效（ZC 实测 iOS 27 的 toolbarVisibility
        // 在无工具栏层级里不生效）。
        .statusBarHidden(editing)
        .onChange(of: wallpaperPickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run { store.setWallpaper(image) }
                }
            }
        }
        .confirmationDialog(
            pendingRemoval.map { "移除“\($0.displayName)”？" } ?? "",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("从主屏幕移除", role: .destructive) {
                if let item = pendingRemoval {
                    MimicDragLog.write("remove item=\(item.id)")
                    store.removeFromDesktop(item)
                }
                pendingRemoval = nil
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        }
        .confirmationDialog("重置主屏幕布局？", isPresented: $showResetLayoutConfirm, titleVisibility: .visible) {
            Button("重置布局", role: .destructive) {
                store.resetLayout()
                exitEditMode()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("图标将恢复为初始排列。")
        }
    }

    private var desktopDimOpacity: Double {
        store.zoomAnimationEnabled ? AppZoomAnimation.desktopDim * Double(zoomController.progress) : 0
    }

    private var desktopScaleFactor: CGFloat {
        store.zoomAnimationEnabled ? 1 - (1 - AppZoomAnimation.desktopScale) * zoomController.progress : 1
    }

    // MARK: 桌面组（壁纸 + 分页 + Dock + 胶囊）

    private func desktopGroup(_ layout: HomeLayout, layoutOrigin: CGPoint) -> some View {
        Group {
            wallpaper
            pages(layout)
            dock(layout)
            pill(layout, layoutOrigin: layoutOrigin)
        }
        .scaleEffect(desktopScaleFactor)
        .allowsHitTesting(openedApp == nil)
    }

    private var wallpaper: some View {
        Group {
            if let image = store.wallpaperImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                DefaultWallpaperView()
            }
        }
        .overlay {
            if colorScheme == .dark {
                Color.black.opacity(0.22)
            }
        }
        .ignoresSafeArea()
        .onTapGesture { if editing { exitEditMode() } }
        .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
    }

    // MARK: 分页（按预览布局渲染，图标让位带 reflow 动画）

    private func pages(_ layout: HomeLayout) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(0..<shownPageCount, id: \.self) { page in
                    pageContent(page, layout)
                        .frame(width: layout.size.width, height: layout.size.height)
                        .id(page)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentPage)
        .scrollDisabled(editing || openedApp != nil)
    }

    private func pageContent(_ page: Int, _ layout: HomeLayout) -> some View {
        let slots = page < shown.pages.count ? shown.pages[page] : []
        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { if editing { exitEditMode() } }
                .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
            ForEach(anchorItems(slots), id: \.item.id) { entry in
                itemCell(entry.item, source: .page(page, entry.slot), layout: layout)
                    .position(cellPosition(page: page, slot: entry.slot, item: entry.item, layout: layout))
            }
        }
    }

    /// 页面上所有条目（空格跳过）。
    private func anchorItems(_ slots: [DesktopItem?]) -> [(slot: Int, item: DesktopItem)] {
        slots.enumerated().compactMap { index, item in
            item.map { (slot: index, item: $0) }
        }
    }

    private func cellPosition(page: Int, slot: Int, item: DesktopItem, layout: HomeLayout) -> CGPoint {
        let frame = layout.iconFrame(slot: slot)
        // 格子 = 图标 + 下方名称；定位点取图标中心下方半个名称高。
        return CGPoint(x: frame.midX, y: frame.midY + 9)
    }

    // MARK: Dock（图标居中排布，无空隙）

    private func dock(_ layout: HomeLayout) -> some View {
        let items = shown.dock.compactMap { $0 }
        return ZStack {
            RoundedRectangle(cornerRadius: layout.dockCornerRadius, style: .continuous)
                .fill(.clear)
                .frame(width: layout.dockFrame.width, height: layout.dockFrame.height)
                .modifier(DockGlass(cornerRadius: layout.dockCornerRadius))
                .position(x: layout.dockFrame.midX, y: layout.dockFrame.midY)
                .onTapGesture { if editing { exitEditMode() } }
                .onLongPressGesture(minimumDuration: 0.4) { if !editing { enterEditMode() } }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                dockCell(item, layout: layout)
                    .position(layout.dockIconCenter(index: index, count: items.count))
            }
        }
    }

    // MARK: 胶囊（第一页「搜索」，其余页页点，与 iOS 26 一致）

    private func pill(_ layout: HomeLayout, layoutOrigin: CGPoint) -> some View {
        let showSearch = (currentPage ?? 0) == 0 && !editing && openedApp == nil
        return Group {
            if showSearch {
                Button {
                    if let settings = TestAppCatalog.app("settings") {
                        openApp(settings, itemID: "pill", fallbackRootFrame: pillFrame(layout, layoutOrigin: layoutOrigin), iconSize: 30)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                        Text("搜索")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white)
                    .frame(height: 30)
                    .padding(.horizontal, 14)
                    .modifier(DockGlass(cornerRadius: 15, capsule: true))
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 7.67) {
                    ForEach(0..<shownPageCount, id: \.self) { page in
                        Circle()
                            .fill(page == (currentPage ?? 0) ? Color.white : Color.white.opacity(0.45))
                            .frame(width: 6.33, height: 6.33)
                    }
                }
                .frame(height: 30)
                .padding(.horizontal, 21)
                .modifier(DockGlass(cornerRadius: 15, capsule: true))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: currentPage)
        .animation(.easeInOut(duration: 0.25), value: showSearch)
        .background { ZoomIconProbe(itemID: "pill", store: zoomController.iconProbes) }
        .position(layout.pillCenter)
    }

    /// 搜索胶囊在 rootSpace 中的帧（缩放动画起点，须与图标帧同系）。
    private func pillFrame(_ layout: HomeLayout, layoutOrigin: CGPoint) -> CGRect {
        CGRect(
            x: layoutOrigin.x + layout.pillCenter.x - 40,
            y: layoutOrigin.y + layout.pillCenter.y - 15,
            width: 80, height: 30
        )
    }

    // MARK: 条目格（网格 / Dock）

    private func itemCell(_ item: DesktopItem, source: DragSource, layout: HomeLayout) -> some View {
        let isDragged = drag?.items.contains(where: { $0.id == item.id }) == true
        return VStack(spacing: 5) {
            itemIcon(item, layout: layout)
                .background(frameReporter(item.id))
                .overlay(alignment: .topLeading) {
                    if editing, isRemovable(item) {
                        MinusBadge(title: item.displayName, diameter: layout.iconSize * EditDesign.minusBadgeDiameterRatio) { pendingRemoval = item }
                            // 圆心正压图标左上角点（iOS 同款，纵向实测低约 2pt）。
                            .offset(x: -EditDesign.minimumTouchSize / 2,
                                    y: -EditDesign.minimumTouchSize / 2 + 2)
                    }
                }
            Text(item.displayName)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .lineLimit(1)
                .frame(width: layout.pitch.width)
        }
        .opacity(isDragged ? 0 : cellOpacity(item))
        .modifier(JiggleModifier(isActive: editing && !isDragged, seed: Self.seed(item.id)))
        .contentShape(Rectangle())
        .onTapGesture { tapItem(item) }
        .gesture(editing ? editDragGesture(itemID: item.id, layout: layout) : nil)
        .contextMenu { if !editing { iconMenu(item) } }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: layout.iconSize * 0.2237, style: .continuous))
        .animation(EditDesign.reflow, value: shown)
    }

    private func dockCell(_ item: DesktopItem, layout: HomeLayout) -> some View {
        let isDragged = drag?.items.contains(where: { $0.id == item.id }) == true
        return itemIcon(item, layout: layout)
            .background(frameReporter(item.id))
            .overlay(alignment: .topLeading) {
                if editing, isRemovable(item) {
                    MinusBadge(title: item.displayName, diameter: layout.iconSize * EditDesign.minusBadgeDiameterRatio) { pendingRemoval = item }
                        .offset(x: -EditDesign.minimumTouchSize / 2,
                                y: -EditDesign.minimumTouchSize / 2 + 2)
                }
            }
            .opacity(isDragged ? 0 : cellOpacity(item))
            .modifier(JiggleModifier(isActive: editing && !isDragged, seed: Self.seed(item.id)))
            .contentShape(Rectangle())
            .onTapGesture { tapItem(item) }
            .gesture(editing ? editDragGesture(itemID: item.id, layout: layout) : nil)
            .contextMenu { if !editing { iconMenu(item) } }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: layout.iconSize * 0.2237, style: .continuous))
            .animation(EditDesign.reflow, value: shown)
    }

    /// 减号徽章只给普通应用（设置不可移除，与 ZC 一致）。
    private func isRemovable(_ item: DesktopItem) -> Bool {
        item.appID != "settings"
    }

    private func cellOpacity(_ item: DesktopItem) -> Double {
        if let openedApp, item.appID == openedApp.id {
            return max(0, 1 - Double(zoomController.progress) * 3)
        }
        return 1
    }

    @ViewBuilder
    private func itemIcon(_ item: DesktopItem, layout: HomeLayout) -> some View {
        if let app = item.app {
            TestAppIcon(app: app, size: layout.iconSize)
        }
    }

    private func frameReporter(_ itemID: String) -> some View {
        ZStack {
            GeometryReader { geo in
                // rootSpace 帧作兜底；正式起点帧由 UIKit 探针 convert 到窗口坐标。
                Color.clear.preference(key: IconFramePreferenceKey.self, value: [itemID: geo.frame(in: .named(DesktopView.rootSpace))])
            }
            ZoomIconProbe(itemID: itemID, store: zoomController.iconProbes)
        }
    }

    // MARK: 拾起的图标（跟随手指，含多选堆叠计数）

    private func liftedIcon(_ drag: DragState, _ layout: HomeLayout) -> some View {
        return ZStack {
            if drag.extras.count >= 2 {
                liftedTile(drag.extras[1], layout: layout)
                    .scaleEffect(EditDesign.liftedScale)
                    .offset(x: 7, y: -7)
                    .opacity(0.7)
            }
            if let extra = drag.extras.first {
                liftedTile(extra, layout: layout)
                    .scaleEffect(EditDesign.liftedScale)
                    .offset(x: 4, y: -4)
                    .opacity(0.85)
            }
            liftedTile(drag.item, layout: layout)
                .scaleEffect(EditDesign.liftedScale)
            if !drag.extras.isEmpty {
                Text("\(drag.items.count)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Color(hex: 0xFF3B30), in: .circle)
                    .offset(x: layout.iconSize / 2 * EditDesign.liftedScale - 4,
                            y: -layout.iconSize / 2 * EditDesign.liftedScale + 4)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .position(drag.center)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func liftedTile(_ item: DesktopItem, layout: HomeLayout) -> some View {
        if let app = item.app {
            TestAppIcon(app: app, size: layout.iconSize)
        }
    }

    // MARK: 编辑模式顶栏（参考 ZC HomeEditControls：左「编辑」菜单、右「完成」）

    private func editControls(_ layout: HomeLayout) -> some View {
        HStack {
            Menu {
                Section {
                    Menu {
                        if store.removedApps.isEmpty {
                            Text("无可添加的应用")
                        } else {
                            ForEach(store.removedApps) { app in
                                Button(app.name) {
                                    store.addToDesktop(appID: app.id, preferredPage: currentPage ?? 0)
                                }
                            }
                        }
                    } label: {
                        Label("添加应用", systemImage: "plus")
                    }
                    Button("编辑壁纸", systemImage: "camera.macro") {
                        wallpaperPickerItem = nil
                        showWallpaperPicker = true
                    }
                    Button("恢复默认壁纸", systemImage: "photo") {
                        store.restoreDefaultWallpaper()
                    }
                    .disabled(store.wallpaperImage == nil)
                }
                Section {
                    Menu {
                        Picker("外观", selection: $store.appearanceMode) {
                            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("外观", systemImage: "paintbrush")
                    }
                }
                Section {
                    Button("重置主屏幕布局", systemImage: "arrow.counterclockwise", role: .destructive) {
                        showResetLayoutConfirm = true
                    }
                }
            } label: {
                EditCapsule(title: "编辑", size: layout.editCapsuleSize)
            }
            .tint(.primary)
            Spacer()
            Button {
                exitEditMode()
            } label: {
                EditCapsule(title: "完成", size: layout.editCapsuleSize)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, layout.editControlsInset)
        .frame(width: layout.size.width)
        .position(x: layout.size.width / 2, y: layout.editControlsCenterY)
        .photosPicker(isPresented: $showWallpaperPicker, selection: $wallpaperPickerItem, matching: .images)
    }

    // MARK: 长按菜单（iOS 式，单色符号；编辑模式下为空，改为拾起拖拽）

    @ViewBuilder
    private func iconMenu(_ item: DesktopItem) -> some View {
        Group {
            if item.appID == "settings" {
                Button("编辑屏幕", systemImage: "apps.iphone") { enterEditModeAfterMenu() }
                Button("编辑壁纸", systemImage: "camera.macro") {
                    wallpaperPickerItem = nil
                    showWallpaperPicker = true
                }
                Menu {
                    Picker("外观", selection: $store.appearanceMode) {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("外观", systemImage: "paintbrush")
                }
            } else {
                Button("编辑屏幕", systemImage: "apps.iphone") { enterEditModeAfterMenu() }
                Button("从主屏幕移除", systemImage: "minus.circle", role: .destructive) {
                    pendingRemoval = item
                }
            }
        }
        .tint(.primary)
    }

    // MARK: 编辑模式进出

    private func enterEditMode() {
        guard !editing else { return }
        MimicDragLog.write("enter edit mode")
        withAnimation(EditDesign.modeChange) { editing = true }
    }

    /// 从长按菜单进编辑模式：等菜单收起后再抖，避免菜单预览落在已倾斜的图标上。
    private func enterEditModeAfterMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + EditDesign.menuCloseDelay) { enterEditMode() }
    }

    private func exitEditMode() {
        guard editing else { return }
        if drag != nil { commitDrop() }
        MimicDragLog.write("exit edit mode")
        withAnimation(EditDesign.modeChange) { editing = false }
    }

    private func tapItem(_ item: DesktopItem) {
        guard Date().timeIntervalSince(dragEndedAt) > 0.3 else { return }
        if editing {
            // 拖拽中点按另一图标：加入堆叠一起移动（iOS 多选拖拽）。
            if let current = drag, current.item.id != item.id, !current.isDropping {
                joinDrag(item)
            }
            return
        }
        if let app = item.app {
            openApp(app, itemID: item.id, fallbackRootFrame: iconFrames[item.id], iconSize: iconFrames[item.id]?.width ?? 68)
        }
    }

    // MARK: 编辑模式拖拽（按住拾起 → 跟随 → 让位/合成/翻页 → 落点飞行）

    /// 手势只捕获 itemID：预览变化时手势值不变，拖动不会被取消；来源在拾起时按当前布局解析。
    private func editDragGesture(itemID: String, layout: HomeLayout) -> some Gesture {
        LongPressGesture(minimumDuration: EditDesign.pickUpDelay, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.rootSpace)))
            .onChanged { value in
                guard case .second(true, let dragValue?) = value else { return }
                dragChanged(itemID: itemID, finger: dragValue.location, start: dragValue.startLocation, layout: layout)
            }
            .onEnded { value in
                guard case .second(_, _) = value else { return }
                iconReleased(itemID: itemID, layout: layout)
            }
    }

    private func resolveDragItem(_ itemID: String) -> (item: DesktopItem, source: DragSource)? {
        for (pageIndex, page) in shown.pages.enumerated() {
            if let slot = page.firstIndex(where: { $0?.id == itemID }), let item = page[slot] {
                return (item, .page(pageIndex, slot))
            }
        }
        if let slot = shown.dock.firstIndex(where: { $0?.id == itemID }), let item = shown.dock[slot] {
            return (item, .dock(slot))
        }
        return nil
    }

    private func dragChanged(itemID: String, finger: CGPoint, start: CGPoint, layout: HomeLayout) {
        guard editing, openedApp == nil else { return }
        if let current = drag, current.item.id != itemID {
            cancelDrag()
        }
        if drag == nil {
            guard let resolved = resolveDragItem(itemID) else { return }
            let item = resolved.item
            let source = resolved.source
            let origin = store.slot(of: item) ?? source.target
            let center = iconCenter(of: origin, item: item, layout: layout)
            let grabOffset = CGSize(width: center.x - start.x, height: center.y - start.y)
            drag = DragState(item: item, source: source, grabOffset: grabOffset, center: center,
                             target: origin, preview: store.currentPreview)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            MimicDragLog.write("pickup item=\(item.id) source=\(source) center=\(Self.pointText(center))")
        }
        guard var current = drag, current.item.id == itemID, !current.isDropping else { return }
        if !current.hasMoved, hypot(finger.x - start.x, finger.y - start.y) > EditDesign.tapSlop {
            current.hasMoved = true
        }
        current.center = CGPoint(x: finger.x + current.grabOffset.width, y: finger.y + current.grabOffset.height)
        drag = current
        followOnDesktop(finger: finger, layout: layout)
    }

    private func iconCenter(of target: DropTarget, item: DesktopItem, layout: HomeLayout) -> CGPoint {
        switch target {
        case .dock:
            let items = shown.dock.compactMap { $0 }
            let index = items.firstIndex(where: { $0.id == item.id }) ?? 0
            return layout.dockIconCenter(index: index, count: items.count)
        case .page(let page, let slot):
            return layout.slotCenter(page: page, slot: slot)
        }
    }

    private func followOnDesktop(finger: CGPoint, layout: HomeLayout) {
        guard let current = drag else { return }
        scheduleReflow(to: dropTarget(at: current.center, layout: layout), layout: layout)
        updatePageTurn(finger: finger, layout: layout)
    }

    // MARK: 落点判定

    /// 拖动图标当前中心对应的落点：Dock 内为 Dock 插入位，否则为最近格子。
    /// 拖过其他图标只触发让位（文件夹已移除，不再合成）。
    private func dropTarget(at center: CGPoint, layout: HomeLayout) -> DropTarget {
        guard let current = drag else { return .page(currentPage ?? 0, 0) }
        if layout.dockFrame.insetBy(dx: -6, dy: -16).contains(center) {
            let items = current.preview.dock.compactMap { $0 }
            var bestIndex = items.count
            var bestDistance = Double.greatestFiniteMagnitude
            for index in 0...items.count {
                let c = layout.dockIconCenter(index: index, count: max(items.count, 1))
                let d = abs(center.x - c.x)
                if d < bestDistance { bestDistance = d; bestIndex = index }
            }
            return .dock(min(bestIndex, DesktopMetrics.dockSlots - 1))
        }
        return dropTargetOnPage(currentPage ?? 0, center: center, layout: layout)
    }

    // MARK: 让位 / 翻页调度

    private func scheduleReflow(to target: DropTarget, layout: HomeLayout) {
        guard target != pendingTarget else { return }
        pendingTarget = target
        reflowWork?.cancel(); reflowWork = nil
        guard target != drag?.target else { return }
        let work = DispatchWorkItem { movePreview(to: target, layout: layout) }
        reflowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + EditDesign.reflowDelay, execute: work)
    }

    private func movePreview(to target: DropTarget, layout: HomeLayout) {
        guard var current = drag else { return }
        if let preview = store.previewMoving(item: current.item, extras: current.extras, to: target) {
            current.target = target
            current.preview = preview
            withAnimation(EditDesign.reflow) { drag = current }
            MimicDragLog.write("reflow target=\(target)")
        }
    }

    private func cancelReflow() {
        pendingTarget = nil
        reflowWork?.cancel(); reflowWork = nil
    }

    private func updatePageTurn(finger: CGPoint, layout: HomeLayout) {
        let edge = EditDesign.pageTurnEdge
        let direction: Int
        if layout.dockFrame.insetBy(dx: -6, dy: -16).contains(finger) {
            direction = 0
        } else if finger.x < edge {
            direction = -1
        } else if finger.x > layout.size.width - edge {
            direction = 1
        } else {
            direction = 0
        }
        guard direction != pageTurnDirection else { return }
        stopPageTurn()
        pageTurnDirection = direction
        guard direction != 0 else { return }
        schedulePageTurn(direction: direction, layout: layout)
    }

    private func schedulePageTurn(direction: Int, layout: HomeLayout) {
        let work = DispatchWorkItem {
            turnPage(by: direction, layout: layout)
            if pageTurnDirection == direction {
                schedulePageTurn(direction: direction, layout: layout)
            }
        }
        pageTurnWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + EditDesign.pageTurnDelay, execute: work)
    }

    private func stopPageTurn() {
        pageTurnWork?.cancel(); pageTurnWork = nil
        pageTurnDirection = 0
    }

    private func turnPage(by direction: Int, layout: HomeLayout) {
        guard let current = drag else { return }
        let next = (currentPage ?? 0) + direction
        guard next >= 0 else { return }
        if next >= current.preview.pages.count {
            let lastHasOthers = current.preview.pages.last?.compactMap({ $0 }).contains { $0.id != current.item.id } ?? false
            guard next == current.preview.pages.count, lastHasOthers else { return }
        }
        withAnimation(.easeInOut(duration: 0.3)) { currentPage = next }
        MimicDragLog.write("page turn to \(next)")
        pendingTarget = nil
        movePreview(to: dropTargetOnPage(next, center: current.center, layout: layout), layout: layout)
    }

    private func dropTargetOnPage(_ page: Int, center: CGPoint, layout: HomeLayout) -> DropTarget {
        let column = Int(((center.x - layout.firstIconCenter.x) / layout.pitch.width).rounded())
        let row = Int(((center.y - layout.firstIconCenter.y) / layout.pitch.height).rounded())
        let clampedColumn = min(max(column, 0), DesktopMetrics.columns - 1)
        let clampedRow = min(max(row, 0), DesktopMetrics.rows - 1)
        return .page(page, clampedRow * DesktopMetrics.columns + clampedColumn)
    }

    // MARK: 松手落点

    private func iconReleased(itemID: String, layout: HomeLayout) {
        dragEndedAt = Date()
        guard let current = drag, current.item.id == itemID else { return }
        drop(layout: layout)
    }

    private func drop(layout: HomeLayout) {
        stopPageTurn()
        cancelReflow()
        guard var current = drag, !current.isDropping else { return }
        startDropWatchdog(itemID: current.item.id, layout: layout)
        // 落点与当前预览不一致时先对齐预览再飞过去。
        let target = dropTarget(at: current.center, layout: layout)
        if target != current.target,
           let preview = store.previewMoving(item: current.item, extras: current.extras, to: target) {
            current.target = target
            current.preview = preview
        }
        let destination = dropDestination(current, layout: layout)
        current.isDropping = true
        drag = current
        withAnimation(EditDesign.drop) { drag?.center = destination }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { commitDrop() }
        MimicDragLog.write("drop item=\(current.item.id) target=\(String(describing: current.target))")
    }

    private func dropDestination(_ current: DragState, layout: HomeLayout) -> CGPoint {
        guard let target = current.target else { return current.center }
        switch target {
        case .dock:
            let items = current.preview.dock.compactMap { $0 }
            let index = items.firstIndex(where: { $0.id == current.item.id }) ?? 0
            return layout.dockIconCenter(index: index, count: items.count)
        case .page(let page, let slot):
            return layout.slotCenter(page: page, slot: slot)
        }
    }

    private func commitDrop() {
        dropWatchdog?.cancel(); dropWatchdog = nil
        guard let current = drag else { return }
        store.commit(current.preview)
        finishDrag()
    }

    private func finishDrag() {
        drag = nil
        pendingTarget = nil
    }

    private func cancelDrag() {
        stopPageTurn()
        cancelReflow()
        dropWatchdog?.cancel(); dropWatchdog = nil
        drag = nil
    }

    /// 落点动画完成回调丢失时兜底提交，避免拖拽卡死（ZC 2.0.0.43 同款看门狗）。
    private func startDropWatchdog(itemID: String, layout: HomeLayout) {
        dropWatchdog?.cancel()
        let work = DispatchWorkItem {
            guard let current = drag, current.isDropping, current.item.id == itemID else { return }
            MimicDragLog.write("drop watchdog fired item=\(itemID)")
            commitDrop()
        }
        dropWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// 第二根手指点按图标加入堆叠（iOS 多选拖拽）。
    private func joinDrag(_ item: DesktopItem) {
        guard var current = drag, !current.isDropping, item.id != current.item.id,
              !current.extras.contains(where: { $0.id == item.id }) else { return }
        current.extras.append(item)
        if let target = current.target,
           let preview = store.previewMoving(item: current.item, extras: current.extras, to: target) {
            current.preview = preview
        }
        withAnimation(EditDesign.reflow) { drag = current }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        MimicDragLog.write("join drag item=\(item.id) stack=\(current.items.count)")
    }

    private static func pointText(_ point: CGPoint) -> String {
        String(format: "(%.0f,%.0f)", point.x, point.y)
    }

    // MARK: 打开 / 关闭应用（iOS 缩放，UIKit 覆盖层驱动）

    private func openApp(_ app: TestApp, itemID: String?, fallbackRootFrame: CGRect?, iconSize: CGFloat) {
        guard openedApp == nil else { return }
        openedApp = app
        zoomController.open(
            app: app, itemID: itemID, fallbackRootRect: fallbackRootFrame, fallbackIconSize: iconSize,
            zoomEnabled: store.zoomAnimationEnabled, dark: colorScheme == .dark, store: store,
            onCloseRequest: { closeApp() },
            onClosed: { openedApp = nil }
        )
    }

    private func closeApp() {
        zoomController.close()
    }

    static func seed(_ id: String) -> Int {
        id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

// MARK: - 编辑抖动（ZC HomeJiggle 同款：三轴正弦摆动，视图结构恒定不闪烁）

struct JiggleModifier: ViewModifier {
    let isActive: Bool
    let seed: Int
    @State private var motion = JiggleMotion.rest

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isActive)) { timeline in
            content
                .rotationEffect(.radians(motion.tilt))
                .offset(x: motion.x, y: motion.y)
                .onChange(of: timeline.date) { _, date in
                    if isActive {
                        motion = JiggleMotion(time: date.timeIntervalSinceReferenceDate, seed: seed)
                    }
                }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                withAnimation(EditDesign.jiggleSettle) { motion = .rest }
            }
        }
        .onDisappear { motion = .rest }
    }
}

struct JiggleMotion: Equatable {
    var tilt: Double
    var x: Double
    var y: Double

    static let rest = JiggleMotion(tilt: 0, x: 0, y: 0)

    init(tilt: Double, x: Double, y: Double) {
        self.tilt = tilt
        self.x = x
        self.y = y
    }

    init(time: TimeInterval, seed: Int) {
        tilt = -EditDesign.jiggleTilt * Self.swing(time + Self.start(seed, motion: 0), oneWay: EditDesign.jiggleTiltDuration)
        x = EditDesign.jiggleShift * Self.swing(time + Self.start(seed, motion: 1), oneWay: EditDesign.jiggleShiftXDuration)
        y = EditDesign.jiggleShift * Self.swing(time + Self.start(seed, motion: 2), oneWay: EditDesign.jiggleShiftYDuration)
    }

    private static func swing(_ time: Double, oneWay: Double) -> Double {
        let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.36, y: 0), endControlPoint: UnitPoint(x: 0.63, y: 1))
        let cycle = (time / oneWay).truncatingRemainder(dividingBy: 2)
        if cycle < 1 {
            return 1 - 2 * curve.value(at: cycle)
        }
        return -1 + 2 * curve.value(at: cycle - 1)
    }

    private static func start(_ seed: Int, motion: UInt64) -> Double {
        var hash = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 &+ (motion &+ 1) &* 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 31
        hash = hash &* 0x94D0_49BB_1331_11EB
        hash ^= hash >> 29
        return Double(hash % 100) / 100
    }
}

// MARK: - 减号徽章（iOS 系统同款：近白色圆 + 深色减号 + 柔和阴影，
// 圆心压在图标左上角点上；直径按图标边长比例，68pt 图标约 28pt）

struct MinusBadge: View {
    let title: String
    let diameter: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("移除\(title)", systemImage: "minus")
                .labelStyle(.iconOnly)
                .font(.system(size: diameter * 0.44, weight: .bold))
                .foregroundStyle(Color(white: 0.12))
                .frame(width: diameter, height: diameter)
                .background(Color(white: 0.94), in: .circle)
                .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1.5)
                .frame(width: EditDesign.minimumTouchSize, height: EditDesign.minimumTouchSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .transition(.scale.combined(with: .opacity))
    }
}

// MARK: - 编辑模式胶囊（ZC HomeEditCapsule 同款）

struct EditCapsule: View {
    let title: String
    let size: CGSize

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minWidth: size.width, minHeight: size.height, maxHeight: size.height)
            .modifier(EditCapsuleGlass())
            .contentShape(.hoverEffect, .capsule)
            .hoverEffect(.highlight)
            .frame(minHeight: EditDesign.minimumTouchSize)
            .contentShape(.rect)
    }
}

struct EditCapsuleGlass: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                colorScheme == .dark ? .clear.interactive() : .clear.tint(Color.white.opacity(0.12)).interactive(),
                in: .capsule
            )
        } else {
            content.background {
                Capsule().fill(Color(white: 0.067))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.12), Color(white: 0.24)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            }
        }
    }
}

// MARK: - 状态栏样式（桌面上浅色文字；.statusBar placement 仅 iOS 27+）

struct StatusBarSchemeModifier: ViewModifier {
    let dark: Bool
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.toolbarColorScheme(dark ? .dark : nil, for: .statusBar)
        } else {
            content
        }
    }
}

// MARK: - Dock 玻璃（ZC HomeGlass 的 dock 样式）

struct DockGlass: ViewModifier {
    let cornerRadius: Double
    var capsule = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if capsule {
                content.glassEffect(colorScheme == .dark ? .clear : .clear.tint(Color.white.opacity(0.12)), in: .capsule)
            } else {
                content.glassEffect(colorScheme == .dark ? .clear : .clear.tint(Color.white.opacity(0.12)), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content.background {
                Group {
                    if capsule {
                        Capsule().fill(Color(white: 0.067))
                            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.12), Color(white: 0.24)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    } else {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color(white: 0.067))
                            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.12), Color(white: 0.24)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    }
                }
            }
        }
    }
}

// MARK: - 默认壁纸（Jonny 的山湖图，与 ZC 默认壁纸同一张）

struct DefaultWallpaperView: View {
    var body: some View {
        // 优先读包内散装 jpg（本地构建不依赖 Assets.car 解码），没有再走资产目录。
        if let path = Bundle.main.path(forResource: "DefaultWallpaper", ofType: "jpg"),
           let image = UIImage(contentsOfFile: path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Image("DefaultWallpaper")
                .resizable()
                .scaledToFill()
        }
    }
}

// MARK: - 应用图标（真实 App Store 图标 / iOS 系统图标仿制 / 字形回退）

enum SeedIconCache {
    private static var cache: [String: UIImage] = [:]
    static func image(_ name: String) -> UIImage? {
        if let cached = cache[name] { return cached }
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
              let image = UIImage(contentsOfFile: path) else { return nil }
        cache[name] = image
        return image
    }
}

struct TestAppIcon: View {
    let app: TestApp
    let size: Double
    var shadow = true

    var body: some View {
        let radius = size * 0.2237
        Group {
            if let iconFile = app.iconFile, let image = SeedIconCache.image(iconFile) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    }
            } else if StockIconView.stockIDs.contains(app.id) {
                StockIconView(app: app, size: size)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(hex: app.topHex), Color(hex: app.bottomHex)],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .overlay {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                        }
                    glyph
                }
                .frame(width: size, height: size)
            }
        }
        .shadow(color: .black.opacity(shadow ? 0.18 : 0), radius: shadow ? 3 : 0, y: shadow ? 1.5 : 0)
    }

    @ViewBuilder
    private var glyph: some View {
        let image = Image(systemName: app.symbol)
            .font(.system(size: size * 0.52, weight: .medium))
        if app.multicolor {
            image.symbolRenderingMode(.multicolor)
        } else {
            image.foregroundStyle(Color(hex: app.glyphHex))
        }
    }
}

/// iOS 系统图标仿制：SF Symbols 字形 + 官方渐变/配色，按 iOS 图标构图绘制。
struct StockIconView: View {
    let app: TestApp
    let size: Double

    static let stockIDs: Set<String> = [
        "settings", "photos", "camera", "clock", "weather", "maps",
        "notes", "calendar", "reminders", "files", "music", "appstore",
    ]

    var body: some View {
        ZStack {
            background
            artwork
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var background: some View {
        switch app.id {
        case "settings":
            LinearGradient(colors: [Color(hex: 0xF2F2F7), Color(hex: 0xC7C7CC)], startPoint: .top, endPoint: .bottom)
        case "camera":
            LinearGradient(colors: [Color(hex: 0xF2F2F7), Color(hex: 0xAEAEB2)], startPoint: .top, endPoint: .bottom)
        case "clock":
            LinearGradient(colors: [Color(hex: 0x1C1C1E), Color(hex: 0x000000)], startPoint: .top, endPoint: .bottom)
        case "weather":
            LinearGradient(colors: [Color(hex: 0x4A90D9), Color(hex: 0x1B4F9C)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "appstore":
            LinearGradient(colors: [Color(hex: 0x3EC6F3), Color(hex: 0x0A5CFF)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "maps":
            Color(hex: 0xF2F7ED)
        default:
            Color.white
        }
    }

    @ViewBuilder
    private var artwork: some View {
        switch app.id {
        case "settings":
            Image(systemName: "gearshape.fill")
                .font(.system(size: size * 0.64, weight: .regular))
                .foregroundStyle(Color(hex: 0x636366))
        case "photos":
            photosPinwheel
        case "camera":
            Image(systemName: "camera.fill")
                .font(.system(size: size * 0.58, weight: .regular))
                .foregroundStyle(Color(hex: 0x3A3A3C))
        case "clock":
            clockFace
        case "weather":
            ZStack {
                Circle()
                    .fill(Color(hex: 0xFFD60A))
                    .frame(width: size * 0.36, height: size * 0.36)
                    .offset(x: -size * 0.17, y: -size * 0.15)
                Image(systemName: "cloud.fill")
                    .font(.system(size: size * 0.60, weight: .regular))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.05, y: size * 0.13)
            }
        case "maps":
            mapsArtwork
        case "notes":
            VStack(spacing: 0) {
                LinearGradient(colors: [Color(hex: 0xFFD60A), Color(hex: 0xFFCC00)], startPoint: .top, endPoint: .bottom)
                    .frame(height: size * 0.34)
                VStack(spacing: size * 0.09) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: size * 0.02)
                            .fill(Color(hex: 0xD1D1D6))
                            .frame(width: size * 0.60, height: size * 0.045)
                    }
                }
                .padding(.top, size * 0.13)
                Spacer()
            }
        case "calendar":
            VStack(spacing: size * 0.01) {
                Text(Self.weekdayText)
                    .font(.system(size: size * 0.155, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xFF3B30))
                Text(Self.dayText)
                    .font(.system(size: size * 0.50, weight: .light))
                    .foregroundStyle(.black)
            }
        case "reminders":
            VStack(alignment: .leading, spacing: size * 0.13) {
                ForEach(Array([0xFF9500, 0x0A84FF, 0x34C759].enumerated()), id: \.offset) { _, hex in
                    HStack(spacing: size * 0.09) {
                        Circle().fill(Color(hex: UInt32(hex))).frame(width: size * 0.10, height: size * 0.10)
                        RoundedRectangle(cornerRadius: size * 0.02)
                            .fill(Color(hex: 0xC7C7CC))
                            .frame(width: size * 0.48, height: size * 0.05)
                    }
                }
            }
        case "files":
            Image(systemName: "folder.fill")
                .font(.system(size: size * 0.60, weight: .regular))
                .foregroundStyle(LinearGradient(colors: [Color(hex: 0x64D2FF), Color(hex: 0x0A84FF)], startPoint: .top, endPoint: .bottom))
        case "music":
            Image(systemName: "music.note")
                .font(.system(size: size * 0.54, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [Color(hex: 0xFC5C7D), Color(hex: 0xFA2D48)], startPoint: .top, endPoint: .bottom))
        case "appstore":
            appStoreGlyph
        default:
            Image(systemName: app.symbol)
                .font(.system(size: size * 0.52, weight: .medium))
                .foregroundStyle(Color(hex: app.glyphHex))
        }
    }

    private var photosPinwheel: some View {
        let colors: [UInt32] = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x32ADE6, 0x0A84FF, 0xBF5AF2, 0xFF6482]
        return ZStack {
            ForEach(0..<8, id: \.self) { index in
                Ellipse()
                    .fill(Color(hex: colors[index]).opacity(0.82))
                    .frame(width: size * 0.17, height: size * 0.36)
                    .offset(y: -size * 0.17)
                    .rotationEffect(.degrees(Double(index) * 45))
            }
        }
    }

    private var clockFace: some View {
        ZStack {
            Circle().fill(.white).frame(width: size * 0.80, height: size * 0.80)
            ForEach(0..<12, id: \.self) { index in
                Capsule()
                    .fill(Color.black.opacity(index % 3 == 0 ? 0.85 : 0.35))
                    .frame(width: size * 0.022, height: size * (index % 3 == 0 ? 0.075 : 0.05))
                    .offset(y: -size * 0.335)
                    .rotationEffect(.degrees(Double(index) * 30))
            }
            Capsule().fill(.black)
                .frame(width: size * 0.055, height: size * 0.23)
                .offset(y: -size * 0.085)
                .rotationEffect(.degrees(-55))
            Capsule().fill(.black)
                .frame(width: size * 0.042, height: size * 0.31)
                .offset(y: -size * 0.125)
                .rotationEffect(.degrees(60))
            Capsule().fill(Color(hex: 0xFF9500))
                .frame(width: size * 0.018, height: size * 0.38)
                .offset(y: -size * 0.11)
                .rotationEffect(.degrees(205))
            Circle().fill(.black).frame(width: size * 0.055, height: size * 0.055)
            Circle().fill(Color(hex: 0xFF9500)).frame(width: size * 0.022, height: size * 0.022)
        }
    }

    private var mapsArtwork: some View {
        ZStack {
            Ellipse().fill(Color(hex: 0xA8E063).opacity(0.75))
                .frame(width: size * 0.85, height: size * 0.55)
                .offset(x: -size * 0.28, y: -size * 0.30)
            Path { path in
                path.move(to: CGPoint(x: -size * 0.1, y: size * 0.62))
                path.addQuadCurve(to: CGPoint(x: size * 0.62, y: size * 0.30), control: CGPoint(x: size * 0.25, y: size * 0.75))
            }
            .stroke(Color(hex: 0x64D2FF), style: StrokeStyle(lineWidth: size * 0.16, lineCap: .round))
            Path { path in
                path.move(to: CGPoint(x: 0, y: size * 0.30))
                path.addLine(to: CGPoint(x: size, y: size * 0.52))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.11))
            Path { path in
                path.move(to: CGPoint(x: size * 0.62, y: 0))
                path.addLine(to: CGPoint(x: size * 0.40, y: size))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.09))
            Path { path in
                path.move(to: CGPoint(x: size * 0.18, y: size * 0.86))
                path.addLine(to: CGPoint(x: size * 0.44, y: size * 0.56))
                path.addLine(to: CGPoint(x: size * 0.66, y: size * 0.40))
            }
            .stroke(Color(hex: 0x0A84FF), style: StrokeStyle(lineWidth: size * 0.05, lineCap: .round, lineJoin: .round))
            ZStack {
                Circle().fill(Color(hex: 0xFF3B30)).frame(width: size * 0.17, height: size * 0.17)
                Circle().fill(.white).frame(width: size * 0.07, height: size * 0.07)
            }
            .offset(x: size * 0.16, y: -size * 0.10)
        }
    }

    private var appStoreGlyph: some View {
        ZStack {
            Capsule().fill(.white)
                .frame(width: size * 0.095, height: size * 0.54)
                .rotationEffect(.degrees(24))
                .offset(x: -size * 0.135)
            Capsule().fill(.white)
                .frame(width: size * 0.095, height: size * 0.54)
                .rotationEffect(.degrees(-24))
                .offset(x: size * 0.135)
            Capsule().fill(.white)
                .frame(width: size * 0.36, height: size * 0.095)
                .offset(y: size * 0.10)
        }
    }

    private static var weekdayText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "EEEE"
        return formatter.string(from: Date())
    }

    private static var dayText: String {
        String(Calendar.current.component(.day, from: Date()))
    }
}

// MARK: - 测试应用占位窗口内容（图标由缩放覆盖层 morph 呈现，此处留占位）

struct TestAppWindowContent: View {
    let app: TestApp
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            VStack(spacing: 18) {
                Color.clear
                    .frame(width: AppZoomAnimation.windowIconSize, height: AppZoomAnimation.windowIconSize)
                Text(app.name)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(dark ? Color.white : Color.black)
                Text("测试应用 · \(dark ? "深色" : "浅色")占位窗口")
                    .font(.system(size: 14))
                    .foregroundStyle(dark ? Color.white.opacity(0.55) : Color.black.opacity(0.5))
            }
            VStack {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(dark ? Color.white.opacity(0.75) : Color.black.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Capsule()
                    .fill(dark ? Color.white.opacity(0.6) : Color.black.opacity(0.35))
                    .frame(width: 134, height: 5)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, 54)
        }
    }
}
