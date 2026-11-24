#if DEBUG
import Foundation

/// [R8 · 2026-11-25] **故障注入**（仅 DEBUG、仅夹具）。
///
/// 为什么必须有：错误态（`Outcome.error`）此前没有任何生产者，也没有可复现的失败样本
/// —— 夹具造不出"模型/网络失败"，于是这条路径**永远无法验收**。
/// 这里给引擎一个一次性的注入点：夹具置位 → 下一次 run 立刻以失败收场 → 走真实的
/// `onError` 链路（不是测试里伪造一个状态）。
///
/// 边界：只在 `#if DEBUG` 编译；生产包里这个符号根本不存在；一次性消费（用后自动清除），
/// 不影响后续正常请求。
enum FaultInjection {
    /// 待注入的失败文案；nil = 不注入。夹具配置 `failRun: true` 时置位。
    nonisolated(unsafe) static var pendingRunFailure: String?

    /// 取出并清除（一次性）。
    static func takeRunFailure() -> String? {
        defer { pendingRunFailure = nil }
        return pendingRunFailure
    }
}
#endif
