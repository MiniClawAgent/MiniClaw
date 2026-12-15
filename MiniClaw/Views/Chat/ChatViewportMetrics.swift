import UIKit

/// 输入栏几何的**唯一事实源**：由输入栏实测写入，控制器读它算 inset。
/// 不走 SwiftUI preference 往返（该链在 overlay 分支上不可靠），也不做任何推导缓存。
@MainActor
final class ChatViewportMetrics: ObservableObject {
    /// 输入栏顶边在屏幕坐标系的位置（0 = 尚未实测）。
    private(set) var barTop: CGFloat = 0
    /// 缓存的是探针视图本身，不是推导出的坐标：键盘动画/几何变化后随时现量。
    weak var anchorView: UIView?

    /// 事实变化时立刻通知唯一滚动权威重算 inset。
    var onChange: (() -> Void)?

    /// 提交前现量一次；只更新事实、不触发 onChange（调用方本次提交已会用新值）。
    func refresh() {
        guard let view = anchorView, view.window != nil else { return }
        barTop = view.convert(view.bounds, to: nil).minY
    }

    func update(top: CGFloat) {
        guard abs(top - barTop) > 0.5 else { return }
        barTop = top
        onChange?()
    }
}
