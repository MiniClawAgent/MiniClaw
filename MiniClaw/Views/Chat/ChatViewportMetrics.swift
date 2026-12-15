import Foundation

/// 输入栏几何的**唯一事实源**：由输入栏实测写入，控制器读它算 inset。
/// 不走 SwiftUI preference 往返（该链在 overlay 分支上不可靠），也不做任何推导缓存。
@MainActor
final class ChatViewportMetrics: ObservableObject {
    /// 输入栏顶边在屏幕坐标系的位置（0 = 尚未实测）。
    private(set) var barTop: CGFloat = 0

    /// 事实变化时立刻通知唯一滚动权威重算 inset。
    var onChange: (() -> Void)?

    func update(top: CGFloat) {
        guard abs(top - barTop) > 0.5 else { return }
        barTop = top
        onChange?()
    }
}
