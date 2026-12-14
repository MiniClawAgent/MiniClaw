//
//  MarkdownSource.swift
//  MiniClaw
//
//  [R4 · 2026-12-01] markdown 原文的提供者。
//
//  为什么需要它：`MessageListItem.assistantBlock(mid, bid)` 只有两个 UUID，
//  正文不在 item 上。任何"从原文测量高度"的实现（HeightBuilder / 自检 / 预计算布局）
//  都必须先能按 (mid, bid) 取到原文，否则只能退化成"按类型给常量"。
//
//  设计：协议只声明"取"，不声明"存"——持有数据的（Snapshot 的 blockIndex、
//  将来的会话模型）各自 adapt，不把存储形状泄漏到这里。
//

import Foundation

@MainActor
protocol MarkdownSource: AnyObject {
    /// 由 (messageID, blockID) 取该块的 markdown 原文；拿不到返回 nil（**不返回空串**）。
    func markdown(messageID: UUID, blockID: UUID) -> String?
    /// 块的渲染形态（思考块需要知道收起/展开）；未知返回 nil。
    func blockState(messageID: UUID, blockID: UUID) -> (kind: String, expanded: Bool)?
    /// 整条消息（用户气泡/整条消息行）的原文；拿不到返回 nil。
    func messageText(messageID: UUID) -> String?
    /// 标题行是否需要第二行放工具徽标（无思考块且有工具）。
    func headerHasTools(messageID: UUID) -> Bool
}

extension MarkdownSource {
    func blockState(messageID: UUID, blockID: UUID) -> (kind: String, expanded: Bool)? { nil }
    func messageText(messageID: UUID) -> String? { nil }
    func headerHasTools(messageID: UUID) -> Bool { false }
}

/// 闭包适配器：让已有字典/模型即时满足协议，不必为此新建类型或改所有权。
final class ClosureMarkdownSource: MarkdownSource {
    let lookup: (UUID, UUID) -> String?

    init(lookup: @escaping (UUID, UUID) -> String?) { self.lookup = lookup }

    func markdown(messageID: UUID, blockID: UUID) -> String? {
        lookup(messageID, blockID)
    }
}

/// 空实现：没有原文来源时用它，而不是隐式返回 ""。
final class EmptyMarkdownSource: MarkdownSource {
    func markdown(messageID: UUID, blockID: UUID) -> String? { nil }
}
