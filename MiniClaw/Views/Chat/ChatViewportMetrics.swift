import UIKit

/// 输入栏几何的**唯一事实源**：由输入栏实测写入，控制器读它算 inset。
/// 不走 SwiftUI preference 往返（该链在 overlay 分支上不可靠），也不做任何推导缓存。
@MainActor
final class ChatViewportMetrics: NSObject, ObservableObject {
    /// 输入栏顶边在屏幕坐标系的位置（0 = 尚未实测）。
    private(set) var barTop: CGFloat = 0
    /// 缓存的是探针视图本身，不是推导出的坐标：键盘动画/几何变化后随时现量。
    weak var anchorView: UIView?

    /// 事实变化时立刻通知唯一滚动权威重算 inset。
    var onChange: (() -> Void)?
    /// [S108] CADisplayLink 动画 tick 的同步回调：tick 时不在 layout 过程中，直接 applyInsets，
    /// 不再 DispatchQueue.main.async 排到下个 runloop（每帧少一次 async 延迟）。
    var onAnimationTick: (() -> Void)?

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
    @discardableResult
    func renotifyAfterLayout(animationTick: Bool = false) -> Bool {
        let before = barTop
        refresh()
        guard abs(barTop - before) > 0.5 else { return false }
        if animationTick, let onAnimationTick { onAnimationTick() } else { onChange?() }
        return true
    }

    private var followLink: CADisplayLink?
    private var followUntil = Date.distantPast
    private var followTicks = 0
    private var followLastTickAt: Date?
    private var followMaxGap: TimeInterval = 0
    private var followStartedAt = Date()

    /// [S105] 用 withAnimation 改 padding 时 SwiftUI 只让 view 的 origin 在动画里变，
    /// 不会逐帧调 probe.layoutSubviews（S104 日志：Chrome reserve=340 之后再无 commit，
    /// 列表不跟）。动画期间主动每帧现量一次 top；结束再补一帧。
    /// [S106] 用 CADisplayLink 与屏幕刷新对齐（S105 用 1/120s 定时器落在 60Hz 屏上
    /// 一帧两 tick、相位漂移 → 用户看到“一顿一顿”）。每次 follow 延长截止时间。
    func followLayoutAnimation(duration: TimeInterval) {
        followUntil = Date().addingTimeInterval(max(0.05, duration) + 0.10)
        if followLink == nil {
            followTicks = 0
            followMaxGap = 0
            followLastTickAt = nil
            followStartedAt = Date()
            let link = CADisplayLink(target: self, selector: #selector(displayLinkTick(_:)))
            // [S109] CADisplayLink 在 iPhone 上默认只跑60Hz；SwiftUI 的 withAnimation 在
            // 16 Pro 上实际是120Hz（S105 的 1/120s 采样能看到每8ms变化的新 top）。
            // 不设 preferredFrameRateRange 等于每两帧才采一次 → 用户看到的一顿一顿。
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            followLink = link
        }
    }

    @objc private func displayLinkTick(_ link: CADisplayLink) {
        let now = Date()
        if let last = followLastTickAt {
            followMaxGap = max(followMaxGap, now.timeIntervalSince(last))
        }
        followLastTickAt = now
        followTicks += 1
        renotifyAfterLayout(animationTick: true)
        if now >= followUntil {
            let span = now.timeIntervalSince(followStartedAt)
            AppLogger.shared.info(
                "[Follow] ticks=\(followTicks) span=\(String(format: "%.2f", span))"
                    + " maxGap=\(String(format: "%.0f", followMaxGap * 1000))ms"
                    + " changedFrames=\(followTicks)",
                category: "Keyboard")
            link.invalidate()
            followLink = nil
        }
    }

}
