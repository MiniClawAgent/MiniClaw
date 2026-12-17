import UIKit

/// 键盘遮挡的**唯一观测点**：只缓存「键盘结束帧」这个事实，遮挡量随几何实时推导。
/// 不写任何 inset/offset；旋转、分屏、台前调度后由控制器调 `recompute()` 重算。
@MainActor
final class ChatKeyboardMetrics {
    private weak var referenceView: UIView?
    /// 仅用于 deinit 注销；deinit 是非隔离的，故显式标注。
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []

    /// 通知驱动的遮挡变化（键盘弹起/收起），由控制器提交给唯一滚动权威。
    var onChange: ((CGFloat) -> Void)?

    private(set) var occlusion: CGFloat = 0
    private var keyboardEndFrame: CGRect?
    /// [S63] 最近一次键盘通知的动画时长/曲线：键盘上抬跟随拿它当基准，稍快一点收尾。
    private(set) var animationDuration: TimeInterval = 0
    private(set) var animationCurve: UIView.AnimationOptions = .curveEaseInOut
    /// 键盘动画窗口（CACurrentMediaTime 基准）：布局由系统动画带起时用它判断「现在还属于键盘跟手区间」。
    private(set) var animationDeadline: CFTimeInterval = 0
    var isKeyboardAnimating: Bool { CACurrentMediaTime() < animationDeadline }

    init(referenceView: UIView) {
        self.referenceView = referenceView
    }

    func start() {
        let center = NotificationCenter.default
        for name in [UIResponder.keyboardWillChangeFrameNotification,
                     UIResponder.keyboardDidChangeFrameNotification,
                     UIResponder.keyboardWillHideNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // queue:.main 已在主线程，用 assumeIsolated 同步处理，与键盘动画同拍。
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
                let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? 0
                MainActor.assumeIsolated { self?.update(frame: frame, animationDuration: duration, curveRaw: curveRaw) }
            })
        }
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// 几何变化后重算；返回遮挡量是否改变，不触发 onChange（由控制器统一提交一次）。
    func recompute() -> Bool {
        let before = occlusion
        measure()
        return abs(occlusion - before) > 0.5
    }

    private func update(frame: CGRect?, animationDuration: TimeInterval, curveRaw: Int) {
        keyboardEndFrame = frame
        self.animationDuration = animationDuration
        switch curveRaw {
        case 1: animationCurve = .curveEaseIn
        case 2: animationCurve = .curveEaseOut
        case 3: animationCurve = .curveLinear
        default: animationCurve = .curveEaseInOut
        }
        animationDeadline = CACurrentMediaTime() + max(0.05, animationDuration)
        let before = occlusion
        measure()
        if abs(occlusion - before) > 0.5 { onChange?(occlusion) }
    }

    private func measure() {
        guard let frame = keyboardEndFrame, let view = referenceView, let window = view.window else {
            occlusion = 0
            return
        }
        // keyboardFrameEnd 是屏幕坐标；转到 window 后与列表底部比较，才是真实遮挡量。
        let keyboardTop = window.convert(frame, from: nil).minY
        let viewBottom = view.convert(view.bounds, to: window).maxY
        occlusion = max(0, viewBottom - keyboardTop)
    }
}
