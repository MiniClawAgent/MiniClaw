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

    /// [S101] SwiftUI 只动 frame.origin、不改 bounds 的布局（去掉 WithAnimation 后改
    /// bottom padding 就是这种）不会触发 ProbeView.layoutSubviews / updateUIView，
    /// viewport.onChange 就丢了 → 列表不跟随。ChatView 在 bottomReserve 变化后
    /// async 调这里：现量 probe 的新顶边，真变了再走一次 onChange。
    func renotifyAfterLayout() {
        let before = barTop
        refresh()
        guard abs(barTop - before) > 0.5 else { return }
        onChange?()
    }

    private var followGeneration = 0

    /// [S105] 用 withAnimation 改 padding 时 SwiftUI 只让 view 的 origin 在动画里变，
    /// 不会逐帧调 probe.layoutSubviews（S104 日志：Chrome reserve=340 之后再无 commit，
    /// 列表不跟）。动画期间主动每帧现量一次 top；结束再补一帧。generation 防旧回调覆盖。
    func followLayoutAnimation(duration: TimeInterval) {
        followGeneration &+= 1
        let generation = followGeneration
        let start = Date()
        let total = max(0.05, duration) + 0.10
        func tick() {
            guard generation == followGeneration else { return }
            renotifyAfterLayout()
            if Date().timeIntervalSince(start) < total {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120.0) { tick() }
            }
        }
        DispatchQueue.main.async { tick() }
    }
}
