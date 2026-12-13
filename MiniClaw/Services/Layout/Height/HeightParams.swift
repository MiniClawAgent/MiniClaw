//
//  HeightParams.swift
//  MiniClaw
//
//  [F50] 测量配置与行身份：纯配置 + 纯键生成，零模型依赖（CLI height-dump 复用）。
//  从 RowHeight.swift 原样搬出，不改逻辑。
//

import Foundation
import CoreGraphics

#if !MINICLAW_HEIGHT_CLI
/// **键的唯一生成入口**（2026-11-28 定案 C）。
///
/// 键 = 稳定身份（UUID 组合）+ 宽度，**不含字符数/内容** ⇒ 播种、写入、prepare 三处同源、永不漂移。
/// 仍是 String，所以 `item_heights` 持久化与 preload 不用改。
enum HeightKeyGen {
    /// 思考块的渲染形态来源（由 Coordinator 注入）；键里必须带展开态。
    nonisolated(unsafe) static var blockStateProvider: ((UUID, UUID) -> (kind: String, expanded: Bool)?)?

    static func text(for item: MessageListItem) -> String {
        switch item {
        case .assistantBlock(let m, let b):
            if let st = blockStateProvider?(m, b), st.kind == "thinking" {
                return "b:\(m.uuidString):\(b.uuidString):e\(st.expanded ? 1 : 0)"
            }
            return "b:\(m.uuidString):\(b.uuidString)"
        case .assistantHeader(let m):       return "h:\(m.uuidString)"
        case .assistantFooter(let m):       return "f:\(m.uuidString)"
        case .wholeMessage(let m):          return "w:\(m.uuidString)"
        default:                            return String(describing: item)
        }
    }

    /// 键**不含宽度**（2026-11-28 实验）：宽度进指纹。
    /// 理由：宽度放进键里时，亚像素抖动会让同一条记录分裂成两条；进指纹则"变宽即失效重测"，语义相同但键稳定。
    static func key(_ item: MessageListItem, width: CGFloat) -> HeightItemKey {
        HeightItemKey(item: text(for: item), widthKey: Int(width.rounded()))
    }

    /// 指纹 = 内容 hash + 排版签名 + **宽度** + 附件形状
    static func fingerprint(item: MessageListItem, width: CGFloat,
                            params: HeightLayoutParams, attachment: String) -> HeightFingerprint {
        let w = UInt64(Int(width.rounded()))
        return HeightFingerprint(contentHash: HeightFingerprint.hash(text(for: item)),
                                 layoutSignature: params.signature ^ (w &* 0x9E3779B97F4A7C15),
                                 attachmentShape: attachment)
    }
}


#endif

/// 内容 + 排版身份。**不含 streaming**：流式是行的运行状态，不是身份
/// （放进来会让「流式→终态」被误判成内容变化，从而绕过 source 保护）。
struct HeightFingerprint: Hashable, Sendable {
    let contentHash: UInt64
    let layoutSignature: UInt64
    let attachmentShape: String

    /// 全量 FNV-1a；与 `ContentFingerprint` 同算法，避免"只比字数"的旧病。
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}

/// 影响 TextKit 排版结果的全部参数。任一变化都必须让旧高度失效。
struct HeightLayoutParams: Hashable {
    var insetTop: CGFloat = 4
    var insetBottom: CGFloat = 4
    var lineFragmentPadding: CGFloat = 0
    var lineSpacing: CGFloat = 0
    var paragraphSpacing: CGFloat = 0
    var maxLines: Int = 0
    var exclusionCount: Int = 0
    /// 块外壳的竖直留白（例：`AssistantBlockView` 的 `.padding(.vertical,2)×2` = 4）。
    /// 行高 = usedRect + insetTop + insetBottom + chrome；chrome 因块类型而异，
    /// **必须显式传入**，且参与 `signature`——改 padding 必须让旧高度失效。
    var chrome: CGFloat = 0

    var signature: UInt64 {
        HeightFingerprint.hash("\(insetTop)|\(insetBottom)|\(lineFragmentPadding)|\(lineSpacing)|\(paragraphSpacing)|\(maxLines)|\(exclusionCount)|\(chrome)")
    }
}

