import Foundation

// MARK: - Token Usage Report

/// 一次 run 结束时上报的单次调用用量聚合（含缓存、耗时、循环次数），
/// 供上层同时写入「全局统计」与「会话级统计」。
struct TokenUsageReport {
    let modelId: String
    let input: Int
    let output: Int
    let cachedRead: Int
    let cachedWrite: Int
    /// [2026-09-15 DSH 对齐] 本步首 token 延迟（请求发出 → 首个生成 token，毫秒）；无样本为 nil。
    let ttftMs: Double?
    /// [2026-09-15 DSH 对齐] 本步解码窗口（首个生成 token → 该步完成，毫秒）；无样本为 nil。
    let decodeMs: Double?
    /// [S138] 本次调用对会话「步」的贡献：每发生一次模型调用=1（会话级累加）。
    /// 不是当前 run 的迭代序号——旧代码传 iterations 会平方级膨胀实际步数。
    let agentLoops: Int
}

