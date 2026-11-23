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

// MARK: - 读侧一致性检查

/// 「store 能不能原样还原首页列表」的检查（切读的前置条件）。
///
/// 比较维度：**顺序**（置顶 + 更新时间降序）、**id 集合**、**标题**、**置顶标记**。
/// 不比较消息内容——列表本来就不读消息。
enum ListReadCheck {
    struct Result {
        var orderMismatch = 0
        var missingInStore = 0
        var extraInStore = 0
        var fieldMismatch: [String: Int] = [:]
        var samples: [String] = []
        var agree: Bool {
            orderMismatch == 0 && missingInStore == 0 && extraInStore == 0 && fieldMismatch.isEmpty
        }
    }

    /// - Parameters:
    ///   - legacy: 当前 UI 用的对象数组（已按显示顺序）
    ///   - snapshot: store 侧投影（已用 `sortForList` 排过）
    static func compare(legacy: [ChatSession], snapshot: [ConversationSnapshot]) -> Result {
        var result = Result()
        let legacyIDs = legacy.map(\.id)
        let snapshotIDs = snapshot.map(\.id)

        let legacySet = Set(legacyIDs)
        let snapshotSet = Set(snapshotIDs)
        result.missingInStore = legacySet.subtracting(snapshotSet).count
        result.extraInStore = snapshotSet.subtracting(legacySet).count

        // 顺序：只在 id 集合一致时有意义
        if result.missingInStore == 0 && result.extraInStore == 0 && legacyIDs != snapshotIDs {
            result.orderMismatch = 1
            for (index, id) in legacyIDs.enumerated() where index < snapshotIDs.count && snapshotIDs[index] != id {
                if result.samples.count < 5 {
                    result.samples.append("order@\(index): legacy=\(id.uuidString.prefix(8)) store=\(snapshotIDs[index].uuidString.prefix(8))")
                }
                break
            }
        }

        let byID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
        for session in legacy {
            guard let snap = byID[session.id] else { continue }
            if snap.title != session.title { result.fieldMismatch["title", default: 0] += 1 }
            if snap.isPinned != session.isPinned { result.fieldMismatch["isPinned", default: 0] += 1 }
            if snap.messageCount != session.messages.count { result.fieldMismatch["messageCount", default: 0] += 1 }
            if abs(snap.updatedAt.timeIntervalSince1970 - session.updatedAt.timeIntervalSince1970) > 0.001 {
                result.fieldMismatch["updatedAt", default: 0] += 1
            }
        }
        return result
    }

    static func line(_ r: Result) -> String {
        let fields = r.fieldMismatch.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let detail = r.samples.isEmpty ? "" : " | \(r.samples.joined(separator: " ; "))"
        return "[P6][listread] \(r.agree ? "AGREE" : "MISMATCH") order=\(r.orderMismatch) "
            + "missing=\(r.missingInStore) extra=\(r.extraInStore) "
            + (fields.isEmpty ? "" : "fields: \(fields)") + detail
    }
}