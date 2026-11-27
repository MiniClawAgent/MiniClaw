//
//  RowTextHost.swift
//  MiniClaw
//
//  [B6 · 2026-11-24] TextKit 1 栈的**唯一装配点**（方案 §4"唯一 LayoutManager 配置"）。
//
//  为什么要有它：改造前有两处各自 new 了一套完全相同的栈——
//  `MarkdownTextView.init()`（屏上绘制/测量宿主，`MarkdownTextView.swift:197`）与
//  `TableCellTextView.init()`（表格内联编辑宿主，`MarkdownAttachments.swift:1959`）。
//  两处配置必须逐字一致（`lineFragmentPadding=0` / `widthTracksTextView`），
//  否则"量"和"画"会在细节上分叉——这正是本次重写要杜绝的形状。
//
//  本文件只装配"储藏 + 排版器 + 容器"三件套；**每个宿主自己的差异**（连续布局开关、
//  内边距、手势、可选中等）仍留在各自 init 里。改栈级配置 ⇒ 只改这里。
//
//  `tools/render_gate.sh` 第 1 条按名字守住：`MiniClawLayoutManager()` 只许在本文件出现。
//

import UIKit

/// TextKit 1 栈装配器。
enum RowTextHost {
    /// 装配一套 TextKit 1 栈：`NSTextStorage → MiniClawLayoutManager → NSTextContainer`。
    ///
    /// 参数用默认值即可满足屏上绘制与表格编辑两个宿主：两者在栈级别**没有差异**，
    /// 差异都在宿主的后置配置里（见文件头）。
    @MainActor
    static func makeStack() -> (storage: NSTextStorage,
                                layoutManager: MiniClawLayoutManager,
                                container: NSTextContainer) {
        let storage = NSTextStorage()
        let layoutManager = MiniClawLayoutManager()
        let container = NSTextContainer()
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        return (storage, layoutManager, container)
    }

    /// [H1 · 2026-11-28] 后台栈：与 `makeStack()` **逐字相同**的配置，但不带 MainActor 隔离，
    /// 供 `RowMeasurer` 在后台任务里装配私有栈（每个任务一份，不跨线程共享）。
    /// 仍然遵守"TextKit 栈只从 RowTextHost 装配"这条门禁。
    nonisolated static func makeStackOffMain() -> (storage: NSTextStorage,
                                                   layoutManager: MiniClawLayoutManager,
                                                   container: NSTextContainer) {
        let storage = NSTextStorage()
        let layoutManager = MiniClawLayoutManager()
        let container = NSTextContainer()
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        return (storage, layoutManager, container)
    }
}
