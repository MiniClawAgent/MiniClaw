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

/// **键的唯一生成入口**（2026-11-28 定案 C）。
///
/// 键 = 稳定身份（UUID 组合）+ 宽度，**不含字符数/内容** ⇒ 播种、写入、prepare 三处同源、永不漂移。
/// 仍是 String，所以 `item_heights` 持久化与 preload 不用改。
enum HeightKeyGen {
    static func text(for item: MessageListItem) -> String {
        switch item {
        case .assistantBlock(let m, let b): return "b:\(m.uuidString):\(b.uuidString)"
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
