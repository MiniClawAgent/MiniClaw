//
//  RowMeasurer.swift
//  MiniClaw
//
//  [H1 · 2026-11-28] 唯一测量实现。
//
//  口径 = 先放开容器（height = greatestFiniteMagnitude），再取 `usedRect + inset`。
//  为什么不用 `sizeThatFits` 当值：它在长文本上比实际排版高约 100pt（MarkdownTextView 注释实证），
//  只能作上限保护。为什么必须"先放开"：容器高度会约束排版，先量后放开得到的是被截断的结果。
//
//  线程：只在后台调用（INV-7）。每个后台任务自带独立 TextKit 栈，不与其他线程共享。
//

import UIKit

struct HeightMeasureRequest {
    let key: HeightItemKey
    let content: NSAttributedString
    let width: CGFloat
    let params: HeightLayoutParams
}

struct HeightMeasureResult: Sendable {
    let key: HeightItemKey
    let height: CGFloat
    let ms: Double
    let lineCount: Int
}

enum RowMeasurer {

    /// 单条测量。必须在后台队列调用。
    static func measure(_ req: HeightMeasureRequest) -> HeightMeasureResult {
        let t0 = CACurrentMediaTime()
        let stack = RowTextHost.makeStackOffMain()
        stack.storage.setAttributedString(req.content)
        let container = stack.container
        container.lineFragmentPadding = req.params.lineFragmentPadding
        container.size = CGSize(width: max(req.width, 1), height: .greatestFiniteMagnitude)
        stack.layoutManager.ensureLayout(for: container)
        let used = stack.layoutManager.usedRect(for: container).height
        // 行高 = 文本高 + 内边距 + 块外壳留白（chrome 由调用方按块类型给，见 RowStyle.chrome(for:)）
        let h = ceil(max(used, 1)) + req.params.insetTop + req.params.insetBottom + req.params.chrome
        let lines = stack.layoutManager.numberOfGlyphs
        return HeightMeasureResult(key: req.key,
                                   height: h,
                                   ms: (CACurrentMediaTime() - t0) * 1000,
                                   lineCount: lines)
    }

    /// 跨 Task 边界传递的请求盒（NSAttributedString 非 Sendable；由后台任务独占构造、只读使用）。
    private final class RequestBox: @unchecked Sendable {
        let reqs: [HeightMeasureRequest]
        init(_ reqs: [HeightMeasureRequest]) { self.reqs = reqs }
    }

    /// 批量测量：单后台任务、串行，避免逐条调度；`completion` 回主线程。
    static func measureBatch(_ reqs: [HeightMeasureRequest],
                             completion: @escaping @Sendable ([HeightMeasureResult]) -> Void) {
        guard !reqs.isEmpty else { completion([]); return }
        let box = RequestBox(reqs)
        Task.detached(priority: .utility) {
            var out: [HeightMeasureResult] = []
            out.reserveCapacity(box.reqs.count)
            for r in box.reqs { out.append(measure(r)) }
            await MainActor.run { completion(out) }
        }
    }
}
