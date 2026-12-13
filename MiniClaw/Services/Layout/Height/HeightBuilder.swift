//
//  HeightBuilder.swift
//  MiniClaw
//
//  [D · 2026-12-01] 阶段 D 的最小桩：所有旧高度路径先收敛到这一个常量，
//  让"删旧实现"可以逐步进行而不炸编译。阶段 R 会用真正的
//  `HeightBuilder.build([Item], width, style) -> HeightTable` 替换它。
//
//  为什么先放桩：一次删 11 个文件会让 1~5 个文件同时编译不过，
//  分步删除时每步仍要能 build。桩是"临时占位"，不是实现。
//

import UIKit

enum HeightBuilder {
    /// 阶段 D 的占位高度（App 会显示得明显不对，这是预期）。
    static func stub(_ item: MessageListItem, width: CGFloat) -> CGFloat { 44 }

    /// 兼容旧调用点的简写（不需要 item 的场合）。
    static func stub() -> CGFloat { 44 }
}

// MARK: - [D] 临时：RankGate 原在 HeightPipeline.swift 内，随该文件删除。
// MessageHeightCache（step 7 才删）仍引用它，先搬到这里，step 7 时一并消失。
enum RankGate {
    static func allowsWrite(existingRank: Int?, newRank: Int, isStale: Bool) -> Bool {
        guard let old = existingRank, !isStale else { return true }
        return newRank >= old
    }
}

// MARK: - [D] 临时：ItemHeightMemory 空实现（原文件已删，学习值机制在 D 阶段直接砍掉）
final class ItemHeightMemory: @unchecked Sendable {
    static let shared = ItemHeightMemory()
    func record(contentKey: String, width: CGFloat, height: CGFloat) {}
    func height(forKey: String, width: CGFloat) -> CGFloat? { nil }
    func preload() {}
}

// MARK: - [D] 临时：RowMeasurer 已删，调用点暂留 —— 内部改调 HeightEngine（唯一测量实现）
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
    static func measure(_ req: HeightMeasureRequest) -> HeightMeasureResult {
        let h = HeightEngine.height(for: req.content, width: req.width, params: req.params)
        return HeightMeasureResult(key: req.key, height: h, ms: 0, lineCount: req.content.length)
    }

    static func measureBatch(_ reqs: [HeightMeasureRequest],
                             completion: @escaping @Sendable ([HeightMeasureResult]) -> Void) {
        let results = reqs.map { measure($0) }
        DispatchQueue.main.async { completion(results) }
    }
}
