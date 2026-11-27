import SwiftUI
import UIKit
import Combine
import Foundation

extension MessageCollectionView.Coordinator {

        func subscribeToLastMessage(_ message: RenderMessage?) {
            guard let message,message.id != lastMessageId else { return }
            lastMessageId = message.id
            lastMessageSub?.cancel()
            lastMessageBlockCountSub?.cancel()

            guard vm?.isProcessing == true else { return }

            lastMessageSub = message.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    guard self.vm?.isProcessing == true else {
                        AppLogger.shared.info("[StreamSub] END — isProcessing=false, cancelling subs, final flush. pendingLayout=\(self.pendingStreamingLayout != nil) tracking=\(self.viewController?.collectionView?.isTracking ?? false) decel=\(self.viewController?.collectionView?.isDecelerating ?? false)", category: "ChatList.Stream")
                        self.lastMessageSub?.cancel()
                        self.lastMessageSub = nil
                        self.lastMessageBlockCountSub?.cancel()
                        self.lastMessageBlockCountSub = nil
                        self.flushStreamingLayout()
                        // Terminal
                        // `pendingSnapshotFlag = true` without rebuilding the
                        // snapshot is actually pending. Gated on NOT-suspendedFlag:
                        // if we're still suspendedFlag we leave `pendingSnapshotFlag`
                        AppLogger.shared.info("[SnapQueue] STREAM-END terminal rescue check — pendingSnapshotFlag=\(self.pendingSnapshotFlag) suspendedFlag=\(self.vm?.streamingUIUpdatesSuspended == true)", category: "ChatList.SnapQueue")
                        if self.pendingSnapshotFlag,self.vm?.streamingUIUpdatesSuspended != true {
                            self.flushPendingSnapshotIfNeeded(caller: "stream-end")
                        } else if self.pendingSnapshotFlag {
                            // Still suspendedFlag at stream-end: cannot safely apply here.
                            // This is the key symptom line:
                            AppLogger.shared.warning("[SnapQueue] ⚠️ STREAM-END left pending (still suspendedFlag) — content in DB, UI frozen until suspend-resume (or next openSession clears it)", category: "ChatList.SnapQueue")
                        }
                        // [2026-11-20] 无论挂起与否，终态都要把最后一条的高度按**最终内容**重测一次，
                        // 否则末行永远停在流式早期的矮高度（真机：cellH=1143 / textNeed=1210）。
                        self.remeasureLastAssistantBlocks(reason: "stream-end")
                        return
                    }
                    self.flushStreamingLayout()
                }

            lastMessageBlockCountSub = message.$blocks
                .map(\.count)
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .dropFirst()
                .sink { [weak self] count in
                    guard let self,let msgs = self.vm?.messages else { return }
                    if self.vm?.streamingUIUpdatesSuspended == true {
                        // [SnapQueue] Deferring snapshot rebuild while suspendedFlag;
                        AppLogger.shared.info("[SnapQueue] DEFER blockCount=\(count) — suspendedFlag, set pendingSnapshotFlag=true (was \(self.pendingSnapshotFlag))", category: "ChatList.SnapQueue")
                        self.pendingSnapshotFlag = true
                        return
                    }
                    self.applySnapshot(messages: msgs, caller: "bind4b-blockCount")
                }
        }

        /// Flush any snapshot that was deferred while streaming UI updates were suspendedFlag.
        // a backstop flush.
        func flushPendingSnapshotIfNeeded(caller: String = "?") {
            guard pendingSnapshotFlag else { return }
            pendingSnapshotFlag = false
            let blocks = vm?.messages.last(where: { $0.role == .assistant })?.blocks.count ?? -1
            // Include blockCount + isProcessing so a
            AppLogger.shared.info("[SnapQueue] FLUSH caller=\(caller) blockCount=\(blocks) isProcessing=\(vm?.isProcessing == true) — applying deferred snapshot", category: "ChatList.SnapQueue")
            if let msgs = vm?.messages { applySnapshot(messages: msgs, caller: "flushPending(\(caller))") }
        }

        func flushStreamingLayout() {
            flushPendingSnapshotIfNeeded(caller: "flushStreamingLayout")

            guard viewController?.collectionView != nil,
                  viewController?.messageListLayout != nil else { return }

            let interval: TimeInterval = scrollMode == .autoScrolling ? 0.1 : 3.0
            let now = Date()
            if now.timeIntervalSince(lastStreamingLayoutTime)<interval {
                if pendingStreamingLayout == nil {
                    let work = DispatchWorkItem { [weak self] in
                        self?.pendingStreamingLayout = nil
                        self?.doFlushStreamingLayout()
                    }
                    pendingStreamingLayout = work
                    DispatchQueue.main.asyncAfter(deadline: .now()+interval,execute: work)
                }
                return
            }
            pendingStreamingLayout?.cancel()
            pendingStreamingLayout = nil
            doFlushStreamingLayout()
        }

        /// 流结束后**强制重测**最后一条 AI 回复的所有块。
        ///
        /// [2026-11-20 文字被截断] 真机日志：流式期间 cell 一路欠高
        /// （`UNDER-HEIGHT cellH=1143 textNeed=1210`），流结束那刻 `STREAM-END` 因
        /// `suspendedFlag=true` 不 flush，随后 settle 只补了快照、**没有重测高度**，
        /// 于是最后几个字的行高永远停在流式早期的值 ⇒ 末行被裁，只能重进会话才恢复。
        func remeasureLastAssistantBlocks(reason: String) {
            guard let vm, let layout = viewController?.messageListLayout,
                  let cv = viewController?.collectionView,
                  let lastAI = vm.messages.last(where: { $0.role == .assistant }) else { return }
            var idxs: [Int] = []
            for b in lastAI.blocks {
                if let i = itemToIndex[.assistantBlock(lastAI.id, b.id)] { idxs.append(i) }
            }
            guard !idxs.isEmpty else { return }
            // [2026-11-25 完成时空白不自愈] 终态重测发生在"流式区间"被清空**之前**：
            // `setEntry` 的"流式行只长不缩"闸门会把这次**收缩**（流式期多算的那一行）直接拒掉，
            // 于是空白留在屏上，只有退出会话重建布局才消失。
            // 流已经结束，这里先清空流式区间再测 —— 终态要的就是精确值，包括变矮。
            layout.streamingCellRanges = []
            // [2026-11-25 分隔线错位] 终态把正文块的渲染产物作废、按完整渲染重来一次：
            // 流式增量渲染与完整渲染在 thematic break（`---`）的段落间距上差约 12pt，
            // 复用旧产物会把偏差固化到终态（重进会话又正常，正是"重新渲染"的差异）。
            for b in lastAI.blocks where b.kind == .text {
                b.invalidateRenderedContent()
                b.cacheRenderedContent()
            }
            for i in idxs { layout.invalidateHeight(at: i, memo: .withMemo) }
            seedHeights(.indices(idxs), rows: prevSnapshotIds, messages: vm.messages, width: cv.bounds.width, reason: .initialLoad)
            layout.invalidateLayout()
            AppLogger.shared.info("[Heights] stream-end remeasure rows=\(idxs.count) reason=\(reason)", category: "ChatList.Heights")
            // [2026-11-21 审计 P7] 这里原先再调一次 `applySnapshot`：会二次全表播种 + 全表 diffable apply
            // + 同步 layoutIfNeeded，是流式收尾那一下可感知顿挫的主要来源。此路径**行集合没变**，
            // 只是高度重测 ⇒ 只重配受影响的可见行即可，避免第二次全表刷新。
            let affected = idxs.compactMap { $0 >= 0 && $0 < prevSnapshotIds.count ? prevSnapshotIds[$0] : nil }
            if !affected.isEmpty {
                var snap = dataSource.snapshot()
                let existing = Set(snap.itemIdentifiers)
                let items = affected.filter { existing.contains($0) }
                if !items.isEmpty {
                    snap.reconfigureItems(items)
                    dataSource.apply(snap, animatingDifferences: false)
                }
            }
            // [2026-11-25 完成时"必须上滑才收拢"] 上面只改了高度条目 + 重配了行，
            // 但**没有触发一次真正的布局落地**：若此刻仍处于拖动冻结（deferSelfSizing），
            // 或数据源 apply 排在下一个 runloop，可见 cell 的 frame 仍是旧值 ⇒ 空白留在屏上，
            // 直到用户滚动触发 settle 才消失。
            // 这里在终态显式走一次 settle（解冻 + 应用延迟高度 + 锚回 offset），
            // 否则就强制同步布局一次，让收拢立刻生效。
            if let cv = viewController?.collectionView {
                if layout.deferSelfSizing {
                    settleAfterInteraction(cv)
                } else {
                    layout.suppressContentOffsetAdjustment = true
                    cv.collectionViewLayout.invalidateLayout()
                    cv.layoutIfNeeded()
                    layout.suppressContentOffsetAdjustment = false
                }
            }
        }

        func doFlushStreamingLayout() {
            lastStreamingLayoutTime = Date()
            guard let layout = viewController?.messageListLayout else { return }
            layout.invalidateLayout()

            if scrollMode == .autoScrolling {
                scheduleCoalescedScroll()
            }
        }

        func scheduleCoalescedScroll() {
            pendingScrollWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let isTracking = self.viewController?.collectionView?.isTracking ?? false
                if self.scrollMode != .autoScrolling || isTracking { return }
                self.scrollToBottomNow()
            }
            pendingScrollWork = work
            DispatchQueue.main.asyncAfter(deadline: .now()+0.08,execute: work)
        }

}
