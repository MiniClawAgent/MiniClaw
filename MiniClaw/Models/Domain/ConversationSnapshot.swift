//
//  ConversationSnapshot.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 T3/P6] 读侧快照：**首页列表要的全部信息**，一个值类型。
//
//  为什么需要它：方案一直说「UI 只读 `ConversationSnapshot`」，但这个类型在代码里并不存在。
//  首页列表真正读的字段分散在 `ChatSession`（对象、@Published、可被任何地方改）里，
//  所以"切读"没法直接做——先要有这么一份不可变投影。
//
//  注意它与 `Conversation` 的分工：`Conversation` 是**存储真源**（含消息与块），
//  `ConversationSnapshot` 是**展示投影**（只有列表要的字段，不含消息体）。
//  列表不需要消息内容，只需要条数与一句摘要——把整条消息链塞进快照会让"读"重新变贵。
//

import Foundation

/// 首页列表一行的数据。全部字段只读。
struct ConversationSnapshot: Sendable, Hashable, Identifiable {
    let id: UUID
    let title: String
    let titleIsPlaceholder: Bool
    let createdAt: Date
    let updatedAt: Date
    let isPinned: Bool
    let runState: RunState
    let modelName: String
    let agentName: String
    let source: String
    let icon: String?
    let iconColor: String?
    /// 消息条数（列表右侧角标）。
    let messageCount: Int
    /// 摘要：优先最后一条 assistant 的 `previewText`，否则回落末条消息正文首行。
    let preview: String

    init(_ conversation: Conversation) {
        id = conversation.id
        title = conversation.title
        titleIsPlaceholder = conversation.titleIsPlaceholder
        createdAt = conversation.createdAt
        updatedAt = conversation.updatedAt
        isPinned = conversation.isPinned
        runState = conversation.runState
        modelName = conversation.modelName
        agentName = conversation.agentName
        source = conversation.source
        icon = conversation.icon
        iconColor = conversation.iconColor
        messageCount = conversation.messages.count
        preview = Self.previewText(from: conversation)
    }

    /// 与 `ChatSession` 的列表摘要口径对齐：优先 `previewText`（最终轮答复正文），
    /// 其次最后一条有正文的消息；取首行、去掉 markdown 前缀，最多 60 字。
    private static func previewText(from conversation: Conversation) -> String {
        if let final = conversation.messages.reversed().first(where: { $0.previewText?.isEmpty == false }),
           let text = final.previewText {
            return clip(text)
        }
        if let last = conversation.messages.reversed().first(where: { message in
            !(message.blocks.first(where: { $0.kind == .text })?.text ?? "").isEmpty
        }), let text = last.blocks.first(where: { $0.kind == .text })?.text {
            return clip(text)
        }
        return ""
    }

    private static func clip(_ raw: String) -> String {
        let firstLine = raw.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? raw
        return String(firstLine.prefix(60))
    }
}

// MARK: - 列表排序

extension ConversationSnapshot {
    /// 首页列表的排序规则。
    ///
    /// **为什么不能直接用 `ConversationStore.allSnapshots()`**：那个接口按"首条消息 seq"排，
    /// 是给诊断/一致性检查用的稳定序，不是给人看的序。首页要的是「置顶在前，
    /// 其余按最后更新降序」。两套序混用会让列表顺序莫名其妙地变——
    /// 这正是切读前必须先固定下来的规则。
    static func sortForList(_ items: [ConversationSnapshot]) -> [ConversationSnapshot] {
        items.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
