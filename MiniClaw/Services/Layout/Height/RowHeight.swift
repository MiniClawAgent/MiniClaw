//
//  RowHeight.swift
//  MiniClaw
//
//  [H1 · 2026-11-28] 高度系统的值对象。语义见同目录 README.md。
//

import UIKit

/// 行身份（不含内容）。`item` 由调用方给稳定标识（例：`b:<msgID>:<blockID>`）。
struct HeightItemKey: Hashable, Sendable {
    let item: String
    let widthKey: Int          // 四舍五入到整数 pt
}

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

    var signature: UInt64 {
        HeightFingerprint.hash("\(insetTop)|\(insetBottom)|\(lineFragmentPadding)|\(lineSpacing)|\(paragraphSpacing)|\(maxLines)|\(exclusionCount)")
    }
}

enum RowHeightSource: Int, Comparable {
    case estimated = 0
    case prewarm = 1
    case ct = 2
    case engine = 3

    static func < (l: RowHeightSource, r: RowHeightSource) -> Bool { l.rawValue < r.rawValue }
}

enum HeightCause: String {
    case seed, final, proposal, reflow, width, font, theme
}

struct RowHeight {
    var committed: CGFloat
    var candidate: CGFloat?          // 手势期只更新它，settle 时提升
    var source: RowHeightSource
    var cause: HeightCause
    var fingerprint: HeightFingerprint
    var at: TimeInterval

    var effective: CGFloat { committed }
}

struct HeightDelta {
    let key: HeightItemKey
    let old: CGFloat
    let new: CGFloat
    var anchored: Bool = false
}
