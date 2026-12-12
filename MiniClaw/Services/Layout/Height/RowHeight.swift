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
    /// 四舍五入到整数 pt。**注意：它不参与相等/hash**——键的身份只有 `item`（稳定身份）。
    /// 宽度只作为记录上的标记，由 `RowHeightStore.height(expectedWidth:)` 校验。
    let widthKey: Int

    static func == (l: HeightItemKey, r: HeightItemKey) -> Bool { l.item == r.item }
    func hash(into hasher: inout Hasher) { hasher.combine(item) }
}

enum RowHeightSource: Int, Comparable {
    case estimated = 0
    case prewarm = 1
    case ct = 2
    case engine = 3

    static func < (l: RowHeightSource, r: RowHeightSource) -> Bool { l.rawValue < r.rawValue }
}

/// 播种的**来因**（显式、无默认值）：决定影子样本的 `trigger`，进而决定是否进 H1 判据。
enum SeedReason: String {
    case initialLoad   // 首次加载 / 快照应用 / 附件重播 → trigger=seed（不进判据）
    case fontChange    // 字号变更触发的整表重测 → trigger=font（进判据）
    case widthChange   // 宽度变更 → trigger=width（进判据；若最终无播种入口则不用）
    case reset         // 诊断页手动清缓存 → trigger=seed（不进判据）

    var trigger: String {
        switch self {
        case .fontChange: return "font"
        case .widthChange: return "width"
        case .initialLoad, .reset: return "seed"
        }
    }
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
    /// 这条记录是**在哪个宽度**下测出来的。键不含宽度（避免抖动分裂），
    /// 所以读的时候必须比对它——否则会读到别的宽度下的高度（S3 实测 cs 差 7577pt 就是这么来的）。
    var widthKey: Int = 0

    var effective: CGFloat { committed }
}

struct HeightDelta {
    let key: HeightItemKey
    let old: CGFloat
    let new: CGFloat
    var anchored: Bool = false
}
