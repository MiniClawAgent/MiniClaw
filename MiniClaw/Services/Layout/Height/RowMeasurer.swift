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
        // [D1 · C2] 测量口径收敛：本处不再自己走 usedRect，统一交给 HeightEngine
        let h = HeightEngine.height(for: req.content, width: req.width, params: req.params)
        let lines = req.content.length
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
