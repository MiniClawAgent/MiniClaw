//
//  HeightEngine.swift
//  MiniClaw
//
//  [D1 · C1 2026-12-01] 唯一测量实现（纯函数，无状态，可单测）。
//
//  口径（与 RowMeasurer 逐字一致，避免"两套口径"再次分叉）：
//    1. 容器先放开（height = greatestFiniteMagnitude），否则量到的是被截断的结果；
//    2. 取 `layoutManager.usedRect(for:).height`（trimmed，去掉行尾空白）；
//    3. 高度 = ceil(max(used, 1)) + insetTop + insetBottom + chrome。
//
//  为什么把 chrome 算在引擎里：块外壳留白是"这一行占多少高"的一部分，
//  放在调用方会出现"A 路径加了、B 路径忘了"的口径分裂。
//
//  线程：每次调用自建独立 TextKit 栈，不共享状态；可在任意线程调用。
//

import UIKit

enum HeightEngine {

    /// 单行测量。`content` 为空时返回 `insetTop + insetBottom + chrome`（结构性 0 + 留白）。
    static func height(for content: NSAttributedString,
                       width: CGFloat,
                       params: HeightLayoutParams) -> CGFloat {
        let usableWidth = max(width, 1)
        guard content.length > 0 else {
            return params.insetTop + params.insetBottom + params.chrome
        }
        let stack = RowTextHost.makeStackOffMain()
        stack.storage.setAttributedString(content)
        let container = stack.container
        container.lineFragmentPadding = params.lineFragmentPadding
        container.size = CGSize(width: usableWidth, height: .greatestFiniteMagnitude)
        stack.layoutManager.ensureLayout(for: container)
        // [F7] usedRect 不计尾部空行；改按字形范围取包围盒（含最后一行）
        let glyphRange = stack.layoutManager.glyphRange(for: container)
        let used = stack.layoutManager.boundingRect(forGlyphRange: glyphRange, in: container).height
        let result = ceil(max(used, 1)) + params.insetTop + params.insetBottom + params.chrome
        return result
    }


    // MARK: - [F56] 测量拆解（CLI 与设备共用同一段实现，仅用于对账）
    struct Breakdown {
        let usedRaw: CGFloat
        let usedCeil: CGFloat
        let usedFloor: CGFloat
        let nLines: Int
        let lineHeights: [CGFloat]
        let fontLineHeight: CGFloat
        let ascender: CGFloat
        let descender: CGFloat
        let leading: CGFloat
        let insetTop: CGFloat
        let insetBottom: CGFloat
        let chrome: CGFloat
        let lineSpacing: CGFloat
        let paragraphSpacing: CGFloat
        let width: CGFloat
        let final: CGFloat
    }

    static func breakdown(for content: NSAttributedString,
                          width: CGFloat,
                          params: HeightLayoutParams) -> Breakdown {
        let usableWidth = max(width, 1)
        let stack = RowTextHost.makeStackOffMain()
        stack.storage.setAttributedString(content)
        let container = stack.container
        container.lineFragmentPadding = params.lineFragmentPadding
        container.size = CGSize(width: usableWidth, height: .greatestFiniteMagnitude)
        stack.layoutManager.ensureLayout(for: container)
        let glyphRange = stack.layoutManager.glyphRange(for: container)
        let usedRaw = stack.layoutManager.boundingRect(forGlyphRange: glyphRange, in: container).height
        var lineHeights: [CGFloat] = []
        var gi = 0
        let lm = stack.layoutManager
        var n = 0
        while gi < lm.numberOfGlyphs, n < 200 {
            var r = NSRange()
            let rect = lm.lineFragmentRect(forGlyphAt: gi, effectiveRange: &r)
            if n < 5 { lineHeights.append(rect.height) }
            n += 1
            gi = NSMaxRange(r)
        }
        var font = UIFont.systemFont(ofSize: 16.5)
        if content.length > 0, let f = content.attribute(.font, at: 0, effectiveRange: nil) as? UIFont { font = f }
        let final = ceil(max(usedRaw, 1)) + params.insetTop + params.insetBottom + params.chrome
        return Breakdown(usedRaw: usedRaw, usedCeil: ceil(max(usedRaw, 1)),
                         usedFloor: floor(max(usedRaw, 1)), nLines: n, lineHeights: lineHeights,
                         fontLineHeight: font.lineHeight, ascender: font.ascender,
                         descender: font.descender, leading: font.leading,
                         insetTop: params.insetTop, insetBottom: params.insetBottom,
                         chrome: params.chrome, lineSpacing: params.lineSpacing,
                         paragraphSpacing: params.paragraphSpacing, width: usableWidth, final: final)
    }

    /// 便捷入口：纯文本 + 字体（测试与占位估算用）。
    static func height(for text: String,
                       font: UIFont,
                       width: CGFloat,
                       params: HeightLayoutParams) -> CGFloat {
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        return height(for: attr, width: width, params: params)
    }

    /// 首帧占位：**只允许偏低，不允许偏高**（INV-D1）。
    /// 宁可让内容往上长，也不先撑大再缩回去。
    static func placeholder(minConstant: CGFloat, textLength: Int, width: CGFloat) -> CGFloat {
        guard textLength > 0, width > 1 else { return minConstant }
        let perLine = max(1, Int(width / 16))
        let lines = max(1, (textLength + perLine - 1) / perLine)
        // 保守下界：宁可偏低（先白一点、往上长），不可偏高（先撑大、往回缩）
        let estimate = CGFloat(lines) * 22 * 0.7
        return max(8, floor(estimate))
    }
}
