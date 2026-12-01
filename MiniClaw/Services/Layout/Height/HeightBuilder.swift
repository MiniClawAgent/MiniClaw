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
