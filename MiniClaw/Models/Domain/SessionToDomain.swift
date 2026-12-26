//
//  SessionToDomain.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] `ChatSession` → `Conversation` 的**写投影**。
//
//  这是 `DomainProjection`（Domain → ChatSession）的反方向，也是"停写 v1"的前提：
//  在此之前，v2 的数据来自「先写 v1 行、再把行映射回来」（`V1DomainMapper`），
//  也就是说 v1 才是写入口。有了本文件，落盘可以直接从内存对象出发写 v2，
//  v1 退化成只读备份（`RewritePhase.v1WriteEnabled = false`）。
//
//  与 `V1DomainMapper` 的区别：那个从**行**出发（带一堆历史字段的兼容推导），
//  这个从**对象**出发（UI 已经算好的终态）。前者随 v1 表一起删除，后者长期保留。
//

import Foundation

enum SessionToDomain {

    /// 整会话投影。顺序沿用 `messages` 数组顺序（UI 只追加），因此 seq 取下标 +1，
    /// 与 `ConversationStore.adopt` 的"先删后插、序号只进不退"口径一致。
    static func conversation(from session: ChatSession) -> Conversation {
        var conversation = Conversation(id: session.id,
                                        kind: .main,
                                        rootID: session.id,
                                        parentID: nil,
                                        depth: 0,
                                        runState: ConversationRuntimeStore.runState(from: session.status),
                                        messages: [])
        conversation.title = session.title
        conversation.titleIsPlaceholder = session.titleIsPlaceholder
        conversation.createdAt = session.createdAt
        conversation.updatedAt = session.updatedAt
        conversation.modelName = session.modelName
        conversation.agentName = session.agentName
        conversation.source = session.source
        conversation.isPinned = session.isPinned
        conversation.reviewedMessageCount = session.reviewedMessageCount
        conversation.icon = session.icon
        conversation.iconColor = session.iconColor
        conversation.thinkingLevel = session.thinkingLevel
        conversation.summary = session.summary
        conversation.compactAnchorID = session.compactAnchorID
        conversation.compactSummary = session.compactSummary
        conversation.disabledMCPServerIDs = session.disabledMCPServerIDs
        conversation.messages = session.messages.enumerated().map { index, message in
            self.message(from: message, seq: Int64(index + 1))
        }
        return conversation
    }

    /// 单条消息 → Domain 消息。
    ///
    /// 块顺序固定为「思考 → 工具 → 正文 → 附件」：v1 里的真实交错顺序靠 `timelineOrder`
    /// 表达，那是 UI 概念；Domain 目前只保证内容不丢、类型正确。切读后 UI 从 Domain 读回时
    /// 会按同一顺序渲染——这一点必须与 `DomainProjection` 保持一致，否则"存回去再读出来"
    /// 会和存之前长得不一样。
    static func message(from message: ChatMessage, seq: Int64) -> Message {
        var blocks: [Block] = []
        var blockSeq: Int64 = 1
        if let reasoning = message.reasoning, !reasoning.isEmpty {
            blocks.append(Block(seq: blockSeq, kind: .thinking, text: reasoning))
            blockSeq += 1
        }
        for call in message.toolCalls {
            guard let data = try? JSONEncoder().encode(call),
                  let json = String(data: data, encoding: .utf8) else { continue }
            blocks.append(Block(id: call.id, seq: blockSeq, kind: .toolCall, payloadJSON: json))
            blockSeq += 1
        }
        if !message.content.isEmpty {
            blocks.append(Block(seq: blockSeq, kind: .text, text: message.content))
            blockSeq += 1
        }
        for path in message.attachments {
            guard let data = try? JSONEncoder().encode(path),
                  let json = String(data: data, encoding: .utf8) else { continue }
            blocks.append(Block(seq: blockSeq, kind: .attachment, payloadJSON: json))
            blockSeq += 1
        }
        var result = Message(id: message.id,
                             seq: seq,
                             role: Message.Role(message.role),
                             blocks: blocks,
                             outcome: outcome(from: message))
        result.createdAt = message.createdAt
        result.apiContextSuffix = message.apiContextSuffix
        result.apiVolatileSnapshot = message.apiVolatileSnapshot
        result.previewText = message.previewText
        result.taskElapsedSeconds = message.taskElapsedSeconds
        result.outputSpeedTPS = message.outputSpeedTPS
        result.errorText = message.errorText
        result.errorKind = message.errorKind
        result.replyModelName = message.replyModelName
        result.replyFinishedAt = message.replyFinishedAt
        if let usage = message.replyUsage,
           let data = try? JSONEncoder().encode(usage),
           let json = String(data: data, encoding: .utf8) {
            result.replyUsageJSON = json
        }
        // [R9] 思考分段要落盘，否则重进后多轮会并成一段（本轮修复的主症状）。
        if !message.reasoningSegments.isEmpty,
           let data = try? JSONEncoder().encode(message.reasoningSegments),
           let json = String(data: data, encoding: .utf8) {
            result.reasoningSegmentsJSON = json
        }
        return result
    }

    /// 终态。`isStreaming == true` ⇒ 未收尾（nil），与 `DomainProjection` 的读回口径对称。
    static func outcome(from message: ChatMessage) -> Outcome? {
        if message.isStreaming { return nil }
        // [R7b · 2026-11-24] **暂停优先**：暂停中的消息此前落到 `completed`（R7 的根因），
        // 刷新后既看不到「已暂停」，也拿不到「继续」入口。放在 stopped/interrupted 之前：
        // 暂停是"等继续"的活跃态，被 stopped 语义覆盖就等于把它降级成终止。
        if message.isPaused { return .paused }
        // [R8 · 2026-11-25] **失败是独立终态**，必须先于 stopped/interrupted 判定：
        // 以前失败被折叠成"正文里一行文案 + wasInterrupted"，库里没有"失败"这个事实。
        if message.errorText != nil { return .error }
        if message.wasStopped == true { return .stopped }
        if message.wasInterrupted { return .interrupted }
        return .completed
    }
}

extension Message.Role {
    /// 旧角色枚举 → Domain 角色。放在写投影层，Domain 不依赖 UI 类型。
    init(_ role: MessageRole) {
        switch role {
        case .user: self = .user
        case .assistant: self = .assistant
        case .system: self = .system
        case .tool: self = .tool
        }
    }
}