import UIKit

/// 键盘遮挡高度的**唯一观测点**：只输出「键盘盖住了参考视图多少」，不写任何 inset/offset。
///
/// 用同一坐标系（window）实测遮挡，避免假设系统是否压缩了列表视图；
/// 键盘弹起、收起、外接键盘、悬浮键盘都走同一条公式。
@MainActor
final class ChatKeyboardMetrics {
    private weak var referenceView: UIView?
    /// 仅用于 deinit 注销；deinit 是非隔离的，故显式标注。
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []

    /// 遮挡高度变化（0 表示键盘不再盖住参考视图）。
    var onChange: ((CGFloat) -> Void)?

    /// 当前值，控制器只把它当作 inset 的输入。
    private(set) var occlusion: CGFloat = 0

    init(referenceView: UIView) {
        self.referenceView = referenceView
    }

    func start() {
        let center = NotificationCenter.default
        for name in [UIResponder.keyboardWillChangeFrameNotification,
                     UIResponder.keyboardWillHideNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // 只把 Sendable 的 CGRect 送进 MainActor，避免跨 actor 传递 Notification。
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                Task { @MainActor in self?.apply(frame: frame) }
            })
        }
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func apply(frame: CGRect?) {
        guard let frame, let view = referenceView, let window = view.window else {
            set(0)
            return
        }
        // keyboardFrameEnd 是屏幕坐标；转到 window 后与列表底部比较，才是真实遮挡量。
        let keyboardTop = window.convert(frame, from: nil).minY
        let viewBottom = view.convert(view.bounds, to: window).maxY
        set(max(0, viewBottom - keyboardTop))
    }

    private func set(_ value: CGFloat) {
        guard abs(value - occlusion) > 0.5 else { return }
        occlusion = value
        onChange?(value)
    }
}
