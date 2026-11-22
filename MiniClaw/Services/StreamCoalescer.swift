import Foundation

/// [阶段 4 · 运行时单一真源] 流式增量合批器：主会话与子代理共用同一实现。
///
/// 语义与既有各写一套的行为保持一致：
/// - `request()`：窗口期内多次请求只触发一次 `flush`（尾包不丢，因为 `flush` 读取的是当前缓冲）；
/// - `flushNow()`：立即触发一次并取消排队（终态落盘前调用，避免尾巴留在窗口里）；
/// - `cancel()`：取消排队但不触发（会话销毁/关闭时用）。
///
/// 线程模型：`@MainActor`。缓冲（思考/正文）本身由调用方持有，本类只负责窗口调度。
@MainActor
final class StreamCoalescer {
    private let window: TimeInterval
    private let flushHandler: @MainActor () -> Void
    private var task: Task<Void, Never>?
    private var scheduled = false

    init(window: TimeInterval = 0.1, flush: @escaping @MainActor () -> Void) {
        self.window = window
        self.flushHandler = flush
    }

    /// 请求一次合批窗口；窗口内重复调用无副作用。
    func request() {
        guard !scheduled else { return }
        scheduled = true
        task = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(self.window * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.scheduled = false
            self.task = nil
            self.flushHandler()
        }
    }

    /// 立即提交（不等窗口），用于终态/关闭前收尾。
    func flushNow() {
        task?.cancel()
        task = nil
        scheduled = false
        flushHandler()
    }

    /// 放弃排队（不提交），用于会话销毁。
    func cancel() {
        task?.cancel()
        task = nil
        scheduled = false
    }
}