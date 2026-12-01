//
//  AttributedStringFactory.swift
//  MiniClaw
//
//  [R3 · 2026-12-01] markdown → NSAttributedString 的唯一入口。
//
//  为什么要有它：测量和渲染必须用**同一份 attr**。此前 R2 的测量要自己造 attr，
//  一旦造法与渲染路径不同源，高度永远对不上（这就是 H2/H3 反复"差 50~200pt"的根因）。
//
//  本文件只做"调用既有实现"，不复制任何解析/渲染逻辑：
//    - 解析：[BlockNode](markdown:)（MiniClawMarkdownParser.swift，全项目唯一 parse 入口）
//    - 渲染：renderMarkdownBlocks(_:)（MarkdownSupport.swift，全项目唯一 render 入口）
//
//  ⚠️ 已知限制（R3 后续要处理）：
//    真实签名里没有 `style` / `width` 参数——渲染用的字号取自 `FontSettings.shared`。
//    所以"同源"目前只涵盖解析与渲染**代码**，字号仍受全局设置影响；
//    等 F 阶段接真实布局时，width 相关的排版（换行位置）不在这里决定。
//
//  ⚠️ 线程约束（2026-12-01 实测）：
//    `renderMarkdownBlocks` 是 @MainActor —— 所以 **attr 必须在主线程造**。
//    但 `HeightEngine.height` 只依赖 TextKit、不依赖视图，**可以在后台测量**。
//    F 阶段的正确拆分：主线程批量造 attr → 后台批量测高 → 回主线程查表布局。
//

import UIKit

@MainActor
enum AttributedStringFactory {

    /// 唯一入口：markdown 原文 → 用于测量与渲染的 attr。
    static func build(markdown: String) -> NSAttributedString {
        let blocks = [BlockNode](markdown: markdown)
        return renderMarkdownBlocks(blocks)
    }

    /// 便于取值判断：原文为空时返回空 attr（上游可据此跳过测量）。
    static func build(markdown: String?) -> NSAttributedString {
        guard let m = markdown, !m.isEmpty else { return NSAttributedString(string: "") }
        return build(markdown: m)
    }
}
