//
//  HeightFallback.swift
//  MiniClaw
//
//  [H4 · D5 前置 2026-11-28] 把 prepare() 里的"无条目常量兜底"抽成纯函数。
//
//  为什么要抽：这段 switch 长在 `MessageListLayout.prepare()` 里，而 prepare() 必须有
//  真实 collectionView 才会执行（单测里调它是空转，实测 2ms 返回且什么都不做），
//  于是"删兜底"这件事**写不出能红的测试**。抽出纯函数后即可直接断言。
//
//  行为与抽取前逐字等价（值、判别条件都不改）；真正的删除留到 D5 第二轮。
//

import CoreGraphics

enum HeightFallback {
    /// 行类型（由内容键解析而来）
    enum Kind: Equatable {
        case assistantBlock(isThinking: Bool)
        case header
        case footer
        case wholeMessage(attachments: Int)
        case unknown
    }

    /// 当前**兜底常量**。返回 nil 的语义留作 D5 之后的"没有兜底"，
    /// 目前所有分支都有值（`.unknown` 为 0，与抽取前一致）。
    static func constant(for kind: Kind) -> CGFloat? {
        switch kind {
        case .assistantBlock(let thinking):
            // 思考块 40（键带 `:eN` 后缀），其余 36
            return thinking ? 40 : 36
        case .header:
            return 28            // header 是常量行
        case .footer:
            return 4             // footer 空态
        case .wholeMessage(let attachments):
            // 用户气泡：带附件实测 118~185，纯文本约 44~70
            return attachments > 0 ? 118 : 48
        case .unknown:
            return 0             // [P3e] 已删除 200 兜底：未知行先给 0
        }
    }

    /// 从内容键解析 Kind —— 与 `contentKey(for:)` 的格式**成对耦合**，改格式须同步改这里。
    static func kind(forKey key: String?) -> Kind {
        guard let key, key.count >= 2 else { return .unknown }
        let prefix = String(key.prefix(2))
        switch prefix {
        case "b:":
            return .assistantBlock(isThinking: key.contains(":e"))
        case "h:":
            return .header
        case "f:":
            return .footer
        case "w:":
            let parts = key.split(separator: ":")
            return .wholeMessage(attachments: Int(parts.last ?? "0") ?? 0)
        default:
            return .unknown
        }
    }

    /// 便捷入口：内容键 → 兜底常量
    static func constant(forKey key: String?) -> CGFloat? {
        constant(for: kind(forKey: key))
    }
}
