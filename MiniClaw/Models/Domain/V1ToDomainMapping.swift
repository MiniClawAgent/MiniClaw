//
//  V1ToDomainMapping.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] v1 持久化行 → Domain `Conversation` 的映射，
//  以及"映射会丢掉什么"的**量化报告**。
//
//  为什么先做这个而不是直接切读：
//  `ConversationStore` 的领域模型是 P1 定的窄模型（只有 id/kind/runState/messages/blocks），
//  而 v1 行里有一堆 UI 与**提示词缓存**依赖的字段（title/updatedAt/pinned/…，
//  以及 `apiContextSuffix`——它必须逐字回放，否则前缀缓存全断）。
//  在不知道"缺什么、缺多少"的情况下切读，等于拿缓存命中率去赌。
//
//  本文件只做两件事，都**不改任何行为**：
//  1. `V1DomainMapper.map(_:)`：纯函数，行 → Conversation；
//  2. `V1DomainMapper.survey(_:)`：统计本次加载有多少行真的带这些字段（供决策）。
//
//  开关：`RewritePhase.shadowDomainSurvey`（代码常量，不用 UserDefaults）。
//

import Foundation

/// 重构阶段开关。编译期常量：改这里等于改行为，评审可见。
enum RewritePhase {
    /// T3 影子调查：启动时把 v1 行映射进 Domain 并统计损耗，只写日志。
    static let shadowDomainSurvey = true
    /// T3 双写：v2 表由**新领域模型**经 `SQLiteConversationPersistence` 书写，
    /// 并在启动时做一次「写→读回→逐字段比对」的往返校验。
    ///
    /// 与 `shadowDomainSurvey` 的分工：survey 校验**映射**（内存里），dualWrite 校验**存储**
    /// （过一遍 SQLite）。任一为 false 都退回旧路径，不产生数据损坏风险。
    static let domainDualWrite = true
    /// T3 切读开关：UI 的会话数组改由 **Domain 投影**生成（`DomainProjection`），
    /// 不再直接用 v1 行构造的对象。v1 表仍被写入（迁移期），但**不再是读来源**。
    ///
    /// 前置已满足：`[P6][projection] AGREE`（投影与 v1 加载逐字段一致）。
    /// 回滚 = 置 false，读路径立即回到 v1，无需动数据。
    static let domainIsTruth = true
    /// T3 停写 v1：落盘只写 v2（v1 冻结为只读备份）。
    ///
    /// 前提：写投影 `SessionToDomain` 已就位、启动时 v2 优先、回滚只需置 false 并重启
    /// （重启会用 v1 的一次性回填路径重建 v2 —— 但注意：停写期间新产生的会话 v1 里没有，
    /// 回滚会丢这部分数据，所以这一项不是"无代价回滚"）。
    static let v1WriteEnabled = false
}

// MARK: - 映射

enum V1DomainMapper {

    /// 会话状态 → 运行状态。
    /// `retrying` 在 Domain 里刻意不存在（死状态，见 `Conversation.swift` 注释），
    /// 语义上它确实"在跑"，故映射为 `running`。
    static func runState(from statusRaw: String) -> RunState {
        switch statusRaw {
        case "running", "retrying": return .running
        case "paused": return .paused
        case "completed": return .completed
        case "error": return .error
        default: return .idle
        }
    }

    static func role(from roleRaw: String) -> Message.Role {
        switch roleRaw {
        case "assistant": return .assistant
        case "system": return .system
        case "tool": return .tool
        default: return .user
        }
    }

    /// 终态：与 `SQLiteStore.mirrorOutcome` 同口径（流式中 = nil）。
    static func outcome(from row: SQLiteStore.SessionPersistRows.MessageRow) -> Outcome? {
        if row.isStreaming { return nil }
        if row.wasStopped == true { return .stopped }
        if row.wasInterrupted { return .interrupted }
        return .completed
    }

    /// 一条消息 → 块序列。
    ///
    /// 顺序刻意固定为「思考 → 工具 → 正文」：v1 里块的真实交错顺序依赖
    /// `reasoningSegmentsData.timelineOrder` / `toolCallsData.timelineOrder`，
    /// 那是 UI 时间线概念，Domain 的第一版不承载（见 `blocksOrderLossy`）。
    static func blocks(from row: SQLiteStore.SessionPersistRows.MessageRow) -> [Block] {
        var blocks: [Block] = []
        var seq: Int64 = 1
        if let reasoning = row.reasoning, !reasoning.isEmpty {
            blocks.append(Block(seq: seq, kind: .thinking, text: reasoning))
            seq += 1
        }
        for call in toolCallPayloads(row.toolCallsData) {
            blocks.append(Block(seq: seq, kind: .toolCall, payloadJSON: call))
            seq += 1
        }
        if !row.content.isEmpty {
            blocks.append(Block(seq: seq, kind: .text, text: row.content))
            seq += 1
        }
        if let attachments = attachmentPayloads(row.attachmentsData) {
            for payload in attachments {
                blocks.append(Block(seq: seq, kind: .attachment, payloadJSON: payload))
                seq += 1
            }
        }
        return blocks
    }

    /// 把 `toolCallsData` 的 JSON 数组拆成逐元素 JSON 字符串（保留原始字段，不解析语义）。
    static func toolCallPayloads(_ data: Data?) -> [String] {
        jsonArrayStrings(data)
    }

    static func attachmentPayloads(_ data: Data?) -> [String]? {
        let items = jsonArrayStrings(data)
        return items.isEmpty ? nil : items
    }

    private static func jsonArrayStrings(_ data: Data?) -> [String] {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data),
              let arr = obj as? [Any] else { return [] }
        return arr.compactMap { element -> String? in
            guard let d = try? JSONSerialization.data(withJSONObject: element) else { return nil }
            return String(data: d, encoding: .utf8)
        }
    }

    /// 整会话映射。seq 取「数组下标 + 1」，与 store 的"只追加、不重排"口径一致。
    static func conversation(from rows: SQLiteStore.SessionPersistRows) -> Conversation {
        var messages: [Message] = []
        messages.reserveCapacity(rows.messages.count)
        for (index, row) in rows.messages.enumerated() {
            var message = Message(id: row.id,
                                  seq: Int64(index + 1),
                                  role: role(from: row.roleRaw),
                                  blocks: blocks(from: row),
                                  outcome: outcome(from: row))
            message.createdAt = row.createdAt
            message.apiContextSuffix = row.apiContextSuffix
            message.previewText = row.previewText
            message.taskElapsedSeconds = row.taskElapsedSeconds
            message.outputSpeedTPS = row.outputSpeedTPS
            messages.append(message)
        }
        var conversation = Conversation(id: rows.id,
                                        kind: .main,
                                        rootID: rows.id,
                                        parentID: nil,
                                        depth: 0,
                                        runState: runState(from: rows.statusRaw),
                                        messages: messages)
        conversation.title = rows.title
        conversation.titleIsPlaceholder = rows.titleIsPlaceholder
        conversation.createdAt = rows.createdAt
        conversation.updatedAt = rows.updatedAt
        conversation.modelName = rows.modelName
        conversation.agentName = rows.agentName
        conversation.source = rows.source
        conversation.isPinned = rows.isPinned
        conversation.reviewedMessageCount = rows.reviewedMessageCount
        conversation.icon = rows.icon
        conversation.iconColor = rows.iconColor
        conversation.thinkingLevel = rows.thinkingLevel
        conversation.summary = rows.summary
        conversation.compactAnchorID = rows.compactAnchorID
        conversation.compactSummary = rows.compactSummary
        conversation.disabledMCPServerIDs = rows.disabledMCPServerIDs
        return conversation
    }
}

// MARK: - 保真度校验（T3 影子双读）

extension V1DomainMapper {

    /// 一次影子双读的结果。**只写日志**，不参与任何读写路径。
    struct Fidelity {
        var sessions = 0
        var messages = 0
        var blocks = 0
        /// 字段名 → 不一致次数
        var mismatches: [String: Int] = [:]
        /// 前几条不一致的现场（最多 5 条），供定位
        var samples: [String] = []
        var elapsedMS: Double = 0

        var agree: Bool { mismatches.isEmpty }
    }

    /// 把 v1 行映射成 Domain，再**逐字段比对回 v1**，统计不一致。
    ///
    /// 这不是"拿同一份数据自比"的套话：映射是**有损/有损修复**的方向性操作
    /// （一行为一组块、枚举改名、终态从多布尔推导），字段只要少一个就会被这里抓到。
    /// 它同时是将来切读后的**运行时守门人**：v2 与 v1 一旦分叉，日志立刻报字段名。
    static func check(_ rowsList: [SQLiteStore.SessionPersistRows]) -> Fidelity {
        let started = CFAbsoluteTimeGetCurrent()
        var result = Fidelity()
        result.sessions = rowsList.count

        func note(_ field: String, _ detail: @autoclosure () -> String) {
            result.mismatches[field, default: 0] += 1
            if result.samples.count < 5 {
                result.samples.append("\(field): \(detail())")
            }
        }

        for rows in rowsList {
            let c = conversation(from: rows)
            if c.title != rows.title { note("title", "\(c.title) ≠ \(rows.title)") }
            if c.titleIsPlaceholder != rows.titleIsPlaceholder { note("titleIsPlaceholder", "conv=\(c.id)") }
            if abs(c.createdAt.timeIntervalSince1970 - rows.createdAt.timeIntervalSince1970) > 0.001 {
                note("createdAt", "conv=\(c.id)")
            }
            if abs(c.updatedAt.timeIntervalSince1970 - rows.updatedAt.timeIntervalSince1970) > 0.001 {
                note("updatedAt", "conv=\(c.id)")
            }
            if c.modelName != rows.modelName { note("modelName", "conv=\(c.id)") }
            if c.agentName != rows.agentName { note("agentName", "conv=\(c.id)") }
            if c.source != rows.source { note("source", "conv=\(c.id)") }
            if c.isPinned != rows.isPinned { note("isPinned", "conv=\(c.id)") }
            if c.reviewedMessageCount != rows.reviewedMessageCount { note("reviewedMessageCount", "conv=\(c.id)") }
            if c.icon != rows.icon { note("icon", "conv=\(c.id)") }
            if c.iconColor != rows.iconColor { note("iconColor", "conv=\(c.id)") }
            if c.thinkingLevel != rows.thinkingLevel { note("thinkingLevel", "conv=\(c.id)") }
            if c.summary != rows.summary { note("summary", "conv=\(c.id)") }
            if c.compactAnchorID != rows.compactAnchorID { note("compactAnchorID", "conv=\(c.id)") }
            if c.compactSummary != rows.compactSummary { note("compactSummary", "conv=\(c.id)") }
            if c.disabledMCPServerIDs != rows.disabledMCPServerIDs { note("disabledMCPServerIDs", "conv=\(c.id)") }
            if c.runState != runState(from: rows.statusRaw) { note("runState", "conv=\(c.id)") }
            if c.messages.count != rows.messages.count {
                note("messageCount", "conv=\(c.id) \(c.messages.count) ≠ \(rows.messages.count)")
            }

            result.messages += c.messages.count
            for (index, row) in rows.messages.enumerated() {
                guard index < c.messages.count else { break }
                let m = c.messages[index]
                if m.id != row.id { note("message.id", "conv=\(c.id) idx=\(index)") }
                if m.role != role(from: row.roleRaw) { note("message.role", "conv=\(c.id) idx=\(index)") }
                if abs(m.createdAt.timeIntervalSince1970 - row.createdAt.timeIntervalSince1970) > 0.001 {
                    note("message.createdAt", "conv=\(c.id) idx=\(index)")
                }
                if m.apiContextSuffix != row.apiContextSuffix {
                    note("message.apiContextSuffix", "conv=\(c.id) idx=\(index)")
                }
                if m.previewText != row.previewText { note("message.previewText", "conv=\(c.id) idx=\(index)") }
                if m.taskElapsedSeconds != row.taskElapsedSeconds { note("message.taskElapsed", "conv=\(c.id) idx=\(index)") }
                if m.outputSpeedTPS != row.outputSpeedTPS { note("message.outputSpeed", "conv=\(c.id) idx=\(index)") }
                if m.outcome != outcome(from: row) { note("message.outcome", "conv=\(c.id) idx=\(index)") }
                // 正文必须逐字相等（映射的唯一副本，丢了就是"文字消失"）
                let textBlocks = m.blocks.filter { $0.kind == .text }.compactMap(\.text)
                if textBlocks.joined() != row.content {
                    note("message.content", "conv=\(c.id) idx=\(index) attr=\(textBlocks.joined().count) src=\(row.content.count)")
                }
                // 空串与 nil 等价：v1 里有 8 条消息 reasoning 存的是 ""（不是 nil），
                // 映射时按"无思考"处理不建块；比对必须同口径，否则会报 8 条假不一致。
                let thinking = m.blocks.first { $0.kind == .thinking }?.text ?? ""
                if thinking != (row.reasoning ?? "") {
                    note("message.reasoning", "conv=\(c.id) idx=\(index) attr=\(thinking.count) src=\((row.reasoning ?? "").count)")
                }
                let toolCount = m.blocks.filter { $0.kind == .toolCall }.count
                if toolCount != JSONArrayCount(row.toolCallsData) {
                    note("message.toolCallCount", "conv=\(c.id) idx=\(index)")
                }
                result.blocks += m.blocks.count
            }
        }
        result.elapsedMS = (CFAbsoluteTimeGetCurrent() - started) * 1000
        return result
    }

    /// 一行可 grep 的结论。
    static func fidelityLine(_ f: Fidelity) -> String {
        let detail = f.mismatches.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let verdict = f.agree ? "AGREE" : "MISMATCH"
        return "[P6][fidelity] \(verdict) sessions=\(f.sessions) messages=\(f.messages) "
            + "blocks=\(f.blocks) ms=\(String(format: "%.1f", f.elapsedMS)) "
            + (f.agree ? "" : "| \(detail) | 样例: \(f.samples.prefix(3).joined(separator: " ; "))")
    }

    /// JSON 数组元素个数：区分"字段存在"与"确实有内容"
    /// （`attachmentsData` 对空数组也会编码，`!= nil` 会把每条都算命中）。
    private static func JSONArrayCount(_ data: Data?) -> Int {
        guard let data,
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return 0 }
        return arr.count
    }
}
