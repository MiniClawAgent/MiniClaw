import Foundation

/// 词元 用量统计的持久化与查询入口。
///
/// 数据来源：每次 LLM 调用的真实用量（服务商在流式响应中上报），或本地估算值（兜底）。
/// 存储位置：`SettingsStore.shared.settings.tokenUsage`，随 settings.json 落盘，跨会话全局累计。
///
/// 约定：所有读写在**主线程**进行（与 SettingsStore 的线程约定一致）。
enum TokenUsageTracker {

    // MARK: - 写入

    /// 记录一次调用的用量。必须在主线程调用。
    /// - Parameters:
    ///   - modelId: 模型 ID（如 "deepseek-chat"）
    ///   - input: 输入 词元 数（含缓存命中部分）
    ///   - output: 输出 词元 数
    ///   - cachedRead: 缓存读取 词元 数（可选）
    ///   - cachedWrite: 缓存写入 词元 数（可选）
    static func record(modelId: String, input: Int, output: Int, cachedRead: Int = 0, cachedWrite: Int = 0) {
        guard input > 0 || output > 0 else { return }
        var stats = SettingsStore.shared.settings.tokenUsage ?? TokenUsageStats()
        applyGlobal(&stats, modelId: modelId, input: input, output: output,
                    cachedRead: cachedRead, cachedWrite: cachedWrite)
        SettingsStore.shared.settings.tokenUsage = stats
        SettingsStore.shared.save()
    }

    /// 累计一次调用到指定会话的用量（按 sessionID 索引）。必须在主线程调用。
    static func recordSession(sessionID: UUID, modelId: String, input: Int, output: Int,
                               cachedRead: Int = 0, cachedWrite: Int = 0,
                               agentLoops: Int = 0, ttftMs: Double? = nil, decodeMs: Double? = nil) {
        // 只带速度样本的报告（input/output/agentLoops 可能为 0）也必须放行，否则会话级速度永远拿不到样本。
        guard input > 0 || output > 0 || agentLoops > 0 || decodeMs != nil else { return }
        var map = SettingsStore.shared.settings.sessionTokenUsage ?? [:]
        let key = sessionID.uuidString
        var d = map[key] ?? SessionTokenUsageData()
        applySession(&d, input: input, output: output, cachedRead: cachedRead, cachedWrite: cachedWrite,
                     agentLoops: agentLoops, ttftMs: ttftMs, decodeMs: decodeMs)
        map[key] = d
        SettingsStore.shared.settings.sessionTokenUsage = map
        SettingsStore.shared.save()
    }

    /// [2026-11-21] 一次 LLM 调用同时记「全局 + 会话级」，只落盘一次。
    /// 此前 AgentRunService 依次调用 record() + recordSession()，每次用量要把整个 settings.json
    /// 编码并原子写两遍（一轮 18 次调用 = 36 次全量写，审计 D9）。
    static func recordCall(_ report: TokenUsageReport, sessionID: UUID) {
        var settings = SettingsStore.shared.settings
        if report.input > 0 || report.output > 0 {
            var stats = settings.tokenUsage ?? TokenUsageStats()
            applyGlobal(&stats, modelId: report.modelId, input: report.input, output: report.output,
                        cachedRead: report.cachedRead, cachedWrite: report.cachedWrite)
            settings.tokenUsage = stats
        }
        var map = settings.sessionTokenUsage ?? [:]
        let key = sessionID.uuidString
        var d = map[key] ?? SessionTokenUsageData()
        applySession(&d, input: report.input, output: report.output,
                     cachedRead: report.cachedRead, cachedWrite: report.cachedWrite,
                     agentLoops: report.agentLoops, ttftMs: report.ttftMs, decodeMs: report.decodeMs)
        map[key] = d
        settings.sessionTokenUsage = map
        SettingsStore.shared.settings = settings
        SettingsStore.shared.save()
    }

    // MARK: - 纯累积（不落盘，供 record / recordSession / recordCall 共用）

    private static func applyGlobal(_ stats: inout TokenUsageStats, modelId: String,
                                    input: Int, output: Int, cachedRead: Int, cachedWrite: Int) {
        let dayKey = dayString(Date())
        var day = stats.daily[dayKey] ?? TokenUsageStats.DayStat()
        day.input += max(0, input)
        day.output += max(0, output)
        day.cachedRead = (day.cachedRead ?? 0) + max(0, cachedRead)
        day.cachedWrite = (day.cachedWrite ?? 0) + max(0, cachedWrite)
        stats.daily[dayKey] = day

        var model = stats.byModel[modelId] ?? TokenUsageStats.ModelStat()
        model.input += max(0, input)
        model.output += max(0, output)
        model.calls += 1
        model.cachedRead = (model.cachedRead ?? 0) + max(0, cachedRead)
        model.cachedWrite = (model.cachedWrite ?? 0) + max(0, cachedWrite)
        stats.byModel[modelId] = model
    }

    private static func applySession(_ d: inout SessionTokenUsageData, input: Int, output: Int,
                                     cachedRead: Int, cachedWrite: Int,
                                     agentLoops: Int, ttftMs: Double?, decodeMs: Double?) {
        d.input += max(0, input)
        d.output += max(0, output)
        d.cachedRead = (d.cachedRead ?? 0) + max(0, cachedRead)
        d.cachedWrite = (d.cachedWrite ?? 0) + max(0, cachedWrite)
        d.agentLoops += agentLoops
        // [2026-09-15 DSH 对齐] 与 `dsh-session-stats` 同口径：只累计「同时带解码窗口与 output token」的步，
        // 吞吐 = ΣdecodeTokens ÷ ΣdecodeMs（求和后相除；不是逐次平均、不是中位数），
        // TTFT 另按 ΣttftMs ÷ ttftSteps 展示平均。
        if let ttft = ttftMs, let decode = decodeMs, decode > 0, output > 0 {
            d.decodeTokens += output
            d.decodeMs += decode
            d.ttftMs += ttft
            d.ttftSteps += 1
        }
    }

    /// [S138] 修复历史 step 膨胀数据（旧代码每调用一次都累加 iterations=1,2,3…，把 108 次调用记成 1889步）。
    /// 旧值无法精确回算；ttftSteps 是当时实际收到有效计时样本的调用数，用作一次性重建的最接近上界。
    /// 迁移只做一次：以后不带计时样本的调用 agentLoops+1 / ttftSteps 不增，不能再拿这个不等式重算。
    static func repairInflatedAgentLoopCountsIfNeeded() {
        let flag = "miniclaw.tokenUsage.agentLoopsRepair.v1"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        defer { UserDefaults.standard.set(true, forKey: flag) }
        guard let original = SettingsStore.shared.settings.sessionTokenUsage, !original.isEmpty else { return }
        var repairs: [(id: String, data: SessionTokenUsageData)] = []
        for (id, value) in original where value.agentLoops > value.ttftSteps {
            var fixed = value
            fixed.agentLoops = value.ttftSteps
            repairs.append((id, fixed))
        }
        guard !repairs.isEmpty else { return }
        var map = original
        for (id, fixed) in repairs { map[id] = fixed }
        SettingsStore.shared.settings.sessionTokenUsage = map
        SettingsStore.shared.save()
        AppLogger.shared.info("[TokenUsage] repaired inflated agentLoops on \(repairs.count) sessions via ttftSteps",
                              category: "Cache", subsystem: "Context")
    }

    /// 读取指定会话的累计用量（无记录时返回 nil）。
    static func sessionUsage(_ id: UUID) -> SessionTokenUsageData? {
        SettingsStore.shared.settings.sessionTokenUsage?[id.uuidString]
    }

    /// 会话删除时清理其用量条目：与 SubagentStore/ContextUsageStore 等会话级数据
    /// 的清理同批执行，防止 settings.json 里的按会话条目只增不减。
    static func clearSession(sessionID: UUID) {
        guard SettingsStore.shared.settings.sessionTokenUsage?[sessionID.uuidString] != nil else { return }
        SettingsStore.shared.settings.sessionTokenUsage?[sessionID.uuidString] = nil
        SettingsStore.shared.save()
    }

    /// 清空全部用量统计（今日 / 本月 / 按模型）。
    static func reset() {
        SettingsStore.shared.settings.tokenUsage = TokenUsageStats()
        SettingsStore.shared.save()
    }

    // MARK: - 查询

    static func today() -> (input: Int, output: Int) {
        guard let day = SettingsStore.shared.settings.tokenUsage?.daily[dayString(Date())] else {
            return (0, 0)
        }
        return (day.input, day.output)
    }

    static func month() -> (input: Int, output: Int) {
        guard let stats = SettingsStore.shared.settings.tokenUsage else { return (0, 0) }
        let prefix = monthPrefix(Date())
        var input = 0, output = 0
        for (key, day) in stats.daily where key.hasPrefix(prefix) {
            input += day.input
            output += day.output
        }
        return (input, output)
    }

    /// 按模型累计，按总 词元 降序排列。
    static func byModel() -> [(model: String, input: Int, output: Int, calls: Int)] {
        guard let stats = SettingsStore.shared.settings.tokenUsage else { return [] }
        return stats.byModel
            .map { (model: $0.key, input: $0.value.input, output: $0.value.output, calls: $0.value.calls) }
            .sorted { ($0.input + $0.output) > ($1.input + $1.output) }
    }

    /// [2026-11-21] 缓存写入的统一口径（唯一来源）：
    /// 优先用上游真值（cache_creation / prompt_cache_miss_tokens）；
    /// 只报命中、不报未命中的网关（如「基元律动」）按「未命中 ≈ 本次新写入缓存」反推，
    /// 语义与 DeepSeek 官方 `prompt_cache_miss_tokens` 相同（prompt − hit），属估算值。
    static func cachedWriteValue(input: Int, cachedRead: Int, reportedWrite: Int) -> Int {
        if reportedWrite > 0 { return reportedWrite }
        return max(0, input - cachedRead)
    }

    /// 全局累计总量（跨所有模型、所有时间）。
    /// - Returns: (input 含缓存, output, cachedRead, cachedWrite)
    static func globalTotals() -> (input: Int, output: Int, cachedRead: Int, cachedWrite: Int) {
        guard let stats = SettingsStore.shared.settings.tokenUsage else {
            return (0, 0, 0, 0)
        }
        var input = 0, output = 0, cr = 0, cw = 0
        for m in stats.byModel.values {
            input += m.input
            output += m.output
            cr += m.cachedRead ?? 0
            // 旧数据/未上报写入的模型按估算值展示，避免全局页永远挂 0。
            cw += cachedWriteValue(input: m.input, cachedRead: m.cachedRead ?? 0,
                                   reportedWrite: m.cachedWrite ?? 0)
        }
        return (input, output, cr, cw)
    }

    /// 是否已有任何用量记录。
    static func hasData() -> Bool {
        !(SettingsStore.shared.settings.tokenUsage?.daily.isEmpty ?? true)
    }

    // MARK: - 日期键

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f
    }()

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        f.timeZone = TimeZone.current
        return f
    }()

    static func dayString(_ date: Date) -> String { dayFormatter.string(from: date) }
    static func monthPrefix(_ date: Date) -> String { monthFormatter.string(from: date) }
}
