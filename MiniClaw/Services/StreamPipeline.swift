import Foundation

/// [P5 · 流式收口] 单一调度器 + 快照代际。
///
/// 现状（重构前）四级节流各自计时：
///   100ms（runtime actor 合批）+ 250ms（Bridge 刷新）+ 150ms（MarkdownView 快照复用）+ 80ms（尾随测量）
/// 且「是否流式」由 `blocks.last` 推断 ⇒ 显示/测量/播种三者相位不同，靠长度比较事后补判。
///
/// 本类型把「调度」与「代际」收成一处：
/// - 一个 tick 只产出**一个** `StreamSnapshot`，携带单调 `generation` 与显式 `isFinal`；
/// - 下游（渲染/测量/高度播种）只接受比当前更新的代际，不匹配即丢弃；
/// - `isFinal` 由终态回调显式置位，不再由「数组最后一块」推断。
///
/// 约束：只做调度与代际，不持有会话内容；缓冲仍由调用方持有（与 `StreamCoalescer` 同构）。
@MainActor
final class StreamPipeline {
    /// 一次流式快照的元信息（内容由调用方按 generation 取）。
    struct Snapshot: Equatable, Sendable {
        let generation: UInt64
        let isFinal: Bool
    }

    /// 下游消费：`generation` 单调递增；`isFinal=true` 之后不应再有新快照。
    typealias Sink = @MainActor (Snapshot) -> Void

    private let window: TimeInterval
    private let sink: Sink
    private var coalescer: StreamCoalescer?
    private var currentGeneration: UInt64 = 0
    private var pendingFinal = false
    private var latestAccepted: UInt64 = 0

    init(window: TimeInterval = 0.1, sink: @escaping Sink) {
        self.window = window
        self.sink = sink
        self.coalescer = StreamCoalescer(window: window) { [weak self] in
            self?.emit()
        }
    }

    /// 请求一次合批（流式增量到达时调用）。
    func request() {
        coalescer?.request()
    }

    /// 终态：立即提交一帧并标记 `isFinal`（不再排队）。
    func finish() {
        pendingFinal = true
        coalescer?.flushNow()
    }

    /// 会话关闭/取消：丢弃排队，不产出快照。
    func cancel() {
        pendingFinal = false
        coalescer?.cancel()
    }

    /// 下游用于判定「这个代际是否过期」。
    func isStale(_ generation: UInt64) -> Bool {
        generation < latestAccepted
    }

    private func emit() {
        currentGeneration &+= 1
        latestAccepted = currentGeneration
        let snap = Snapshot(generation: currentGeneration, isFinal: pendingFinal)
        sink(snap)
        if pendingFinal {
            // 终态后清空调度器，防止迟到增量再产出代际。
            coalescer?.cancel()
        }
    }
}