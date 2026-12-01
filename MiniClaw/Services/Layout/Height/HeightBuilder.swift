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

// MARK: - [D] 临时：HeightFillQueue 的空实现（原文件已删，调用点暂留）
// F 阶段会用 HeightBuilder.build 取代它；现在所有方法都是 no-op。
final class HeightFillQueue: @unchecked Sendable {
    struct Payload {
        let key: HeightItemKey
        let attr: NSAttributedString
        let width: CGFloat
        let params: HeightLayoutParams
        let legacyH: CGFloat
        let fingerprint: HeightFingerprint
        let sessionToken: String
        let trigger: String

        init(key: HeightItemKey, attr: NSAttributedString, width: CGFloat,
             params: HeightLayoutParams, legacyH: CGFloat,
             fingerprint: HeightFingerprint, sessionToken: String, trigger: String) {
            self.key = key; self.attr = attr; self.width = width; self.params = params
            self.legacyH = legacyH; self.fingerprint = fingerprint
            self.sessionToken = sessionToken; self.trigger = trigger
        }
    }

    static let shared = HeightFillQueue()
    private(set) var enqueued = 0
    private(set) var filled = 0
    private(set) var failed = 0
    private(set) var staleDropped = 0
    private(set) var overflowDropped = 0
    var pendingSnapshot: Int { 0 }
    private(set) var sessionTokenSnapshot = ""

    func setSessionToken(_ t: String) { sessionTokenSnapshot = t }
    func fillOne(_ p: Payload) { enqueued += 1 }
    func fill(_ ps: [Payload]) { enqueued += ps.count }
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
