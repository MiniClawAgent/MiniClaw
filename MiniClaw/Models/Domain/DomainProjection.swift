//
//  DomainProjection.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] Domain → `ChatSession` 投影（**切读的核心零件**）。
//
//  为什么需要它：UI（首页列表、会话页、导出、CLI）吃的都是 `ChatSession` 这个对象图，
//  而新真源是 `Conversation` 值类型。切读最省事、风险最低的做法不是重写视图，
//  而是**把 Domain 投影成 UI 认识的对象**，让视图一行不改就换了数据来源。
//
//  方向说明（重要）：
//  - `V1DomainMapper` 是 **v1 行 → Domain**（迁移期用，带兼容税）；
//  - 本文件是 **Domain → ChatSession**（新架构用，长期存在）。
//  两件事不能合并：前者会随 v1 表一起删除，后者要一直留着。
//

import Foundation

enum DomainProjection {

    /// 一个会话投影成 UI 对象。消息顺序沿用聚合数组顺序（store 只追加、不重排）。
    static func session(from conversation: Conversation) -> ChatSession {
        let session = ChatSession(id: conversation.id,
                                  title: conversation.title,
                                  modelName: conversation.modelName,
                                  agentName: conversation.agentName,
                                  source: conversation.source,
                                  status: ConversationRuntimeStore.sessionStatus(from: conversation.runState),
                                  isPinned: conversation.isPinned)
        session.titleIsPlaceholder = conversation.titleIsPlaceholder
        session.createdAt = conversation.createdAt
        session.updatedAt = conversation.updatedAt
        session.reviewedMessageCount = conversation.reviewedMessageCount
        session.icon = conversation.icon
        session.iconColor = conversation.iconColor
        session.thinkingLevel = conversation.thinkingLevel
        session.summary = conversation.summary
        session.compactAnchorID = conversation.compactAnchorID
        session.compactSummary = conversation.compactSummary
        session.disabledMCPServerIDs = conversation.disabledMCPServerIDs
        session.attachMessages(conversation.messages.map(message(from:)))
        return session
    }

    /// 一条 Domain 消息投影成气泡。块序列按类型回收：正文拼文本、思考取 thinking、
    /// 工具调用逐个解码、附件还原成路径数组。
    static func message(from m: Message) -> ChatMessage {
        let text = m.blocks.filter { $0.kind == .text }.compactMap(\.text).joined()
        let msg = ChatMessage(id: m.id,
                              role: MessageRole(m.role),
                              content: text)
        msg.createdAt = m.createdAt
        // [R7b · 2026-11-24] 三态还原：paused 必须回到 `Phase.paused`，否则「继续」入口
        // （`MiniClawChatBridge:115` 用 `lastAssistant?.isPaused` 恢复 canResume）永远不可达。
        switch m.outcome {
        case .none: msg.setPhase(.streaming)
        case .paused: msg.setPhase(.paused)
        default: msg.setPhase(.finished)
        }
        msg.wasStopped = (m.outcome == .stopped)
        // [R8] 失败不再伪装成"中断"：还原独立错误字段，渲染层据此出红色错误卡。
        msg.wasInterrupted = (m.outcome == .interrupted)
        if m.outcome == .error {
            msg.errorText = m.errorText ?? "本轮执行失败"
            msg.errorKind = m.errorKind ?? "unknown"
        }
        msg.reasoning = m.blocks.first { $0.kind == .thinking }?.text
        // [R9] 还原思考分段（带 timelineOrder）：多轮回复据此重新交错，
        // 不再退化成"一段思考 + 一堆工具堆在开头"。
        if let json = m.reasoningSegmentsJSON, let data = json.data(using: .utf8),
           let segs = try? JSONDecoder().decode([ReasoningSegment].self, from: data), !segs.isEmpty {
            msg.reasoningSegments = segs
        }
        msg.apiContextSuffix = m.apiContextSuffix
        msg.apiVolatileSnapshot = m.apiVolatileSnapshot
        msg.previewText = m.previewText
        msg.taskElapsedSeconds = m.taskElapsedSeconds
        msg.outputSpeedTPS = m.outputSpeedTPS
        msg.replyModelName = m.replyModelName
        msg.replyFinishedAt = m.replyFinishedAt
        if let json = m.replyUsageJSON, let data = json.data(using: .utf8),
           let usage = try? JSONDecoder().decode(ReplyTokenUsage.self, from: data) {
            msg.replyUsage = usage
        }
        msg.toolCalls = m.blocks.filter { $0.kind == .toolCall }.compactMap { block in
            guard let json = block.payloadJSON?.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(ToolCallEvent.self, from: json)
        }
        msg.attachments = m.blocks.filter { $0.kind == .attachment }.compactMap { block in
            guard let json = block.payloadJSON?.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(String.self, from: json)
        }
        return msg
    }

    // MARK: - 切读自检

    /// 投影结果与 v1 加载结果的一致性（**决定"能不能甩掉 v1"**）。
    ///
    /// 与 `[P6][fidelity]` 的分工：fidelity 验"v1 行 → Domain"没丢东西；
    /// 本检查验"Domain → UI 对象"没丢东西。两条都 AGREE，才说明投影链路可替代 v1。
    struct Check {
        var sessions = 0
        var messages = 0
        var mismatches: [String: Int] = [:]
        var samples: [String] = []
        var agree: Bool { mismatches.isEmpty }

        mutating func note(_ field: String, _ detail: @autoclosure () -> String) {
            mismatches[field, default: 0] += 1
            if samples.count < 5 { samples.append("\(field): \(detail())") }
        }
    }

    /// - Parameters:
    ///   - projected: Domain 投影出的对象（按 id 索引）
    ///   - legacy:  v1 加载出的对象
    static func check(projected: [ChatSession], legacy: [ChatSession]) -> Check {
        var result = Check()
        result.sessions = legacy.count
        var byID = Dictionary(uniqueKeysWithValues: projected.map { ($0.id, $0) })
        for old in legacy {
            guard let new = byID.removeValue(forKey: old.id) else {
                result.note("missing", "\(old.id.uuidString.prefix(8))")
                continue
            }
            if new.title != old.title { result.note("title", "\(old.id.uuidString.prefix(8))") }
            if new.isPinned != old.isPinned { result.note("isPinned", "\(old.id.uuidString.prefix(8))") }
            if new.statusRaw != old.statusRaw { result.note("status", "\(old.id.uuidString.prefix(8))") }
            if abs(new.updatedAt.timeIntervalSince1970 - old.updatedAt.timeIntervalSince1970) > 0.001 {
                result.note("updatedAt", "\(old.id.uuidString.prefix(8))")
            }
            if new.messages.count != old.messages.count {
                result.note("messageCount", "\(old.id.uuidString.prefix(8)) \(new.messages.count)≠\(old.messages.count)")
            }
            result.messages += new.messages.count
            for (index, oldMessage) in old.messages.enumerated() where index < new.messages.count {
                let newMessage = new.messages[index]
                if newMessage.id != oldMessage.id { result.note("msg.id", "\(old.id.uuidString.prefix(8))#\(index)") }
                if newMessage.content != oldMessage.content { result.note("msg.content", "\(old.id.uuidString.prefix(8))#\(index)") }
                if newMessage.roleRaw != oldMessage.roleRaw { result.note("msg.role", "\(old.id.uuidString.prefix(8))#\(index)") }
                if (newMessage.reasoning ?? "") != (oldMessage.reasoning ?? "") {
                    result.note("msg.reasoning", "\(old.id.uuidString.prefix(8))#\(index)")
                }
                if newMessage.toolCalls.count != oldMessage.toolCalls.count {
                    result.note("msg.toolCalls", "\(old.id.uuidString.prefix(8))#\(index)")
                }
                if (newMessage.apiContextSuffix ?? "") != (oldMessage.apiContextSuffix ?? "") {
                    result.note("msg.apiSuffix", "\(old.id.uuidString.prefix(8))#\(index)")
                }
            }
        }
        for extra in byID.keys { result.note("extra", "\(extra.uuidString.prefix(8))") }
        return result
    }

    static func line(_ c: Check) -> String {
        let detail = c.mismatches.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let samples = c.samples.isEmpty ? "" : " | \(c.samples.prefix(3).joined(separator: " ; "))"
        return "[P6][projection] \(c.agree ? "AGREE" : "MISMATCH") sessions=\(c.sessions) "
            + "messages=\(c.messages) " + (c.agree ? "" : "| \(detail)") + samples
    }
}

// MARK: - 角色映射

extension MessageRole {
    /// `Message.Role` → 旧角色枚举。放在投影层，避免 Domain 依赖 UI 类型。
    init(_ role: Message.Role) {
        switch role {
        case .user: self = .user
        case .assistant: self = .assistant
        case .system: self = .system
        case .tool: self = .tool
        }
    }
}