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

// MARK: - [D] 临时：RankGate 原在 HeightPipeline.swift 内，随该文件删除。
// MessageHeightCache（step 7 才删）仍引用它，先搬到这里，step 7 时一并消失。
enum RankGate {
    static func allowsWrite(existingRank: Int?, newRank: Int, isStale: Bool) -> Bool {
        guard let old = existingRank, !isStale else { return true }
        return newRank >= old
    }
}
