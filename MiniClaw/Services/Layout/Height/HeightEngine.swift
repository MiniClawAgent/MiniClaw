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
        let used = stack.layoutManager.usedRect(for: container).height
        return ceil(max(used, 1)) + params.insetTop + params.insetBottom + params.chrome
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
        let estimate = CGFloat(lines) * 22 * 0.8
        // 必须 ≤ minConstant：常量本身就可能高于真实值（实测短块 36 vs 引擎 32）
        return max(8, min(estimate, minConstant * 3))
    }
}
