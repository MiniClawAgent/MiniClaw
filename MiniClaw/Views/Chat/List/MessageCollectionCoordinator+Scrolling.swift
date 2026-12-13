import SwiftUI
import UIKit
import Combine
import Foundation

extension MessageCollectionView.Coordinator {

        ///

        /// separately).
        static func item(_ item: MessageListItem,belongsTo messageId: UUID) -> Bool {
            switch item {
            case .assistantBlock(let mid,_): return mid == messageId
            case .assistantFooter(let mid): return mid == messageId
            case .wholeMessage,.assistantHeader: return false
            }
        }

        public func isNearBottom() -> Bool {
            return isWithinBottom(nearBottomThreshold)
        }

        /// 带容差的"是否在底部"：键盘弹起后视口变矮，用默认阈值会把"其实还在底部"
        /// 判成"不在底部"，故回调里用更宽的容差复核一次。
        public func isNearBottom(_ tolerance: CGFloat) -> Bool {
            return isWithinBottom(tolerance)
        }

        public func isAtContentTop(_ threshold: CGFloat = 8) -> Bool {
            guard let cv = viewController?.collectionView else { return false }
            return cv.contentOffset.y <= -cv.adjustedContentInset.top+threshold
        }

        public func isWithinBottom(_ threshold: CGFloat) -> Bool {
            guard let cv = viewController?.collectionView else { return true }
            let maxOffset = cv.contentSize.height-cv.bounds.height+cv.adjustedContentInset.bottom
            return maxOffset-cv.contentOffset.y<threshold
        }

        public func scrollToLastItem(animated: Bool = false) {
            guard let cv = viewController?.collectionView else { return }
            let section = cv.numberOfSections-1
            guard section >= 0 else { return }
            let item = cv.numberOfItems(inSection: section)-1
            guard item >= 0 else { return }
            cv.scrollToItem(at: IndexPath(item: item,section: section),at: .bottom,animated: animated)
        }

        /// 滚到指定消息的**首行**（`at: .top`）。
        ///
        /// [2026-09-13 补读路径] 此前 `AppState.scrollToMessageID` 只有**写入点**
        /// （`HomeView` 搜索结果点击）和**清空点**（`ChatView.onAppear`）——全库无读取点，
        /// 列表侧也从没有"滚到某条消息"的能力（只有贴底 / 上一轮）⇒ 点搜索结果只进会话、不定位。
        /// 本函数补上这条能力，并作为该语义的**唯一入口**（与 `scrollToBottomNow`、
        /// `scrollToPreviousUserTurn` 并列的第三个滚动落点）。
        ///
        /// 定位失败**必须显式**（禁静默降级）：目标不在当前快照里就记一条日志后原样返回。
        /// 一条消息可能横跨多行（assistant = header + N 个块 + footer），故取**首个**归属它的行。
        public func scrollToMessage(id: UUID,animated: Bool = true) {
            guard let cv = viewController?.collectionView,let ds = dataSource else { return }
            let items = ds.snapshot().itemIdentifiers
            guard let firstIdx = items.firstIndex(where: { $0.messageId == id }) else {
                return
            }
            // 定位到历史消息 = 用户开始浏览：必须先关掉贴底闸门，否则流式更新或会话载入的
            // 自动贴底会立刻把这次跳转拽回底部 —— 与 `scrollViewWillBeginDragging` 同一处理。
            scrollMode = .userBrowsing
            clampAfterSessionLoad = false
            cv.scrollToItem(at: IndexPath(item: firstIdx,section: 0),at: .top,animated: animated)
            // 与 `scrollToPreviousUserTurn` 同源：立即 + 动画结束后各同步一次滚动标志 ——
            // UIKit 的动画滚动不一定在稳定位置发出终止 `scrollViewDidScroll`。
            DispatchQueue.main.async { [weak self] in self?.syncScrollFlags() }
            if animated {
                DispatchQueue.main.asyncAfter(deadline: .now()+0.4) { [weak self] in
                    self?.syncScrollFlags()
                }
            }
        }

        public func currentViewportUserTurn() -> (index: Int,total: Int) {
            guard let cv = viewController?.collectionView,
                  let vm,let ds = dataSource else { return (-1,0) }
            let msgs = vm.messages
            let userIds = msgs.compactMap { $0.role == .user ? $0.id : nil }
            guard !userIds.isEmpty else { return (-1,0) }
            let topItemMsgId: UUID? = cv.indexPathsForVisibleItems.min()
                .flatMap { ds.itemIdentifier(for: $0) }
                .flatMap { Self.messageId(of: $0) }
            let topMsgIdx = topItemMsgId.flatMap { id in msgs.firstIndex(where: { $0.id == id }) } ?? 0
            let anchorY = msgs[...topMsgIdx].reversed().first(where: { $0.role == .user })?.id ?? userIds.first!
            return (userIds.firstIndex(of: anchorY) ?? -1,userIds.count)
        }

        /// - First tap: scroll to the user message of the turn the viewport is
        /// currently in (nearest role==.user at or above the top visible item).
        /// - Repeated taps (no intervening drag / new message / etc): each tap
        /// goes to the PREVIOUS turn's user message.
        /// - At the first turn already: stay put, no overscroll.
        public func scrollToPreviousUserTurn(animated: Bool = true) {
            guard let cv = viewController?.collectionView,
                  let vm,let ds = dataSource else { return }
            let msgs = vm.messages
            guard !msgs.isEmpty else { return }

            let userIds = msgs.compactMap { $0.role == .user ? $0.id : nil }
            guard !userIds.isEmpty else {
                if cv.numberOfSections>0,cv.numberOfItems(inSection: 0)>0 {
                    cv.scrollToItem(at: IndexPath(item: 0,section: 0),at: .top,animated: animated)
                }
                return
            }

            // anchorY).
            let topItemMsgId: UUID? = cv.indexPathsForVisibleItems.min()
                .flatMap { ds.itemIdentifier(for: $0) }
                .flatMap { Self.messageId(of: $0) }
            let topMsgIdx = topItemMsgId.flatMap { id in msgs.firstIndex(where: { $0.id == id }) } ?? 0
            let currentAnchor = msgs[...topMsgIdx].reversed().first(where: { $0.role == .user })?.id ?? userIds.first!

            // Decide the target: if the viewport is already at the anchorY we last
            // turn; otherwise land on the current turn's anchorY first.
            let target: UUID
            if lastJumpedUserId == currentAnchor,
               let pos = userIds.firstIndex(of: currentAnchor),pos>0 {
                target = userIds[pos-1]
            } else {
                target = currentAnchor
            }

            guard let targetItem = ds.snapshot().itemIdentifiers.first(where: {
                if case .wholeMessage(let id) = $0,id == target { return true }
                return false
            }),let ip = ds.indexPath(for: targetItem) else {
                return
            }

            cv.scrollToItem(at: ip,at: .top,animated: animated)
            // - the immediate main.async catches the common case;
            // - the delayed one covers UIKit's animated scrollToItem, whose
            // internal animation may not fire a terminal scrollViewDidScroll
            // at the settled offset. 0.4s covers the default scroll animation.
            DispatchQueue.main.async { [weak self] in
                self?.syncScrollFlags()
            }
            if animated {
                DispatchQueue.main.asyncAfter(deadline: .now()+0.4) { [weak self] in
                    self?.syncScrollFlags()
                }
            }
        }

        /// Base contentInset.top (without sub-viewport overflowH compensation).
        ///
        /// [T2 修正 2026-09-12] **顶部留白 = 常量**（`appBaseContentInsetTop`，iOS26+ 为 0）。
        /// 之前的两次模型错误：
        ///   ① 用「容器瞬时安全区」当数据源 → 它在 116 ↔ 0 之间切换；
        ///   ② 用 `navBar.frame.maxY`(=116) 当留白 → 那是**导航栏在窗口中的位置**，
        ///      而不是「CV 缺失的覆盖量」。稳态 `safeAreaInsets.top == 0` 恰好证明
        ///      **CV 的 frame 本来就在导航栏下方** ⇒ 顶部留白**本就应为 0**，加上 116 就多出大片空白。
        /// 常量 0 同时带来关键性质：**该值不切换** ⇒ `.never` 下 `adjustedContentInset` 恒定
        /// ⇒ UIKit 无需补偿 ⇒ 入口期不再位移。
        ///
        /// [2026-09-14 顶部磨砂·第三版 · 上述②的前提已反转]
        /// 顶部要做成"跟首页一样"（内容从栏下穿过、系统在内容滑过时给栏上材质），
        /// **前提是 CV 的 frame 必须穿过顶栏**；frame 一穿过，首条消息就必须让开
        /// "状态栏 + 导航栏"这一段 ⇒ 顶部留白从 0 变为**顶栏真实高度**（`TopBarInset`）。
        /// 于是②"多出 116pt 空白"不再成立（那时 frame 在栏下、现在在栏上）。
        ///
        /// ⚠️ **取值纪律一个字没变**：`TopBarInset.height` 仍是**不切换的常量**
        ///（只在方向变化/首次出现时刷新），绝不用容器瞬时安全区 —— 那才是 116↔0 位移事故的成因。
        /// `.never` + 常量 ⇒ `adjustedContentInset` 恒定 ⇒ UIKit 不介入补偿。
        public var baseContentInsetTop: CGFloat {
            appBaseContentInsetTop
        }

        /// App 自有顶部基础留白。见上方 2026-09-14 注：语义已从"0"改为"顶栏真实高度"。
        public var appBaseContentInsetTop: CGFloat {
            TopBarInset.height
        }

        /// contentInset.bottom — it reads this base and adds overflowH.

        ///
        /// Compensate by inflating `contentInset.bottom` by the overflowH
        ///
        /// `baseBottomInset + (needs ? overflowH : 0)`.
        ///
        @discardableResult
        public func applySubViewportCompensation(caller: String = "?", forceRelax: Bool = false) -> Bool {
            guard let cv = viewController?.collectionView else { return false }
            // [2026-09-09 NaN/异常值治理] CV 尚未完成布局时 bounds.height 为 0：
            // visibleH = 0 - safeAreaTop - bottomInsetBase 变成**负数** → overflowH
            // 虚增一整个视口高度 → 单调补偿把 bottom inset 抬到数千 pt；下一帧
            // bounds 就绪后与 inflated inset 相减得到大负数/非有限值，是「会话首帧、
            // 键盘弹出收起」时 CoreGraphics NaN 告警成片的直接来源。
            // 布局未就绪就整体跳过——补偿每帧重算且幂等，下一帧自然会补上。
            guard cv.bounds.height > 1 else { return false }
            // [T2] 用**稳定的顶部留白**（= `baseContentInsetTop`，取 window 安全区 + 导航栏 frame）
            // 替代会切换的 `cv.safeAreaInsets.top`：否则顶端一换，`visibleH → overflowH →
            // desiredBottomInset` 全跟着变，底部留白变化 ⇒ 整块内容位移（传导路径）。
            let safeAreaTop = baseContentInsetTop
            let bottomInsetBase = baseBottomInset
            let visibleH = cv.bounds.height-safeAreaTop-bottomInsetBase
            let overflowH = cv.contentSize.height-visibleH
            // contentSize - bounds + adjustedContentInset.top + adjustedContentInset.bottom
            let rawMaxOff = cv.contentSize.height-cv.bounds.height+bottomInsetBase+safeAreaTop
            let needsCompensation = overflowH>0 && rawMaxOff <= 0
            let prevBottomInset = cv.contentInset.bottom

            // grows token-by-token. The naive `desired = needs ? base+overflowH
            // mid-screen back to the bottom by ~overflowH pt (observed: 114pt
            //
            let priorInflation = max(0,prevBottomInset-bottomInsetBase)
            let canSafelyRelax = rawMaxOff >= priorInflation-0.5
            let desiredBottomInset: CGFloat
            if needsCompensation {
                desiredBottomInset = max(prevBottomInset,bottomInsetBase+overflowH)
            } else if forceRelax || canSafelyRelax {
                desiredBottomInset = bottomInsetBase
            } else {
                desiredBottomInset = prevBottomInset
            }
            let bottomInsetWillChange = abs(prevBottomInset-desiredBottomInset)>0.5
            if bottomInsetWillChange {
                let reason: String
                if desiredBottomInset<prevBottomInset {
                    reason = forceRelax ? "RELAX-FORCED" : "RELAX-SAFE (rawMaxOff≥priorInfl)"
                } else if needsCompensation && prevBottomInset <= bottomInsetBase+0.5 {
                    reason = "ENGAGE (overflowH=\(String(format: "%.0f", overflowH)))"
                } else {
                    reason = "GROW (overflowH=\(String(format: "%.0f", overflowH)))"
                }
                cv.contentInset.bottom = desiredBottomInset
            }
            // [Stage 1 · §6.3.1 A7] 此处原有 `if scrollMode == .autoScrolling { … }` 整块。
            // 去掉注释后块内只有 6 个纯读取的 `let` 绑定与一个**空体 `if`**，且 `offsetBefore`
            // 全库仅此一处声明、零读取 ⇒ **零副作用、零可观察行为**（证明见计划 §6.3.1），已删除。
            return needsCompensation
        }

        /// [T1 2026-09-12] 转场期间被推迟的贴底请求存放在 Coordinator 主体声明处
        /// （`MessageCollectionView.pendingEntryPin` —— 扩展不能声明存储属性）。

        public func scrollToBottomNow(animated: Bool = false) {
            guard let cv = viewController?.collectionView else { return }
            // [T1 2026-09-12 · 入会话时序] push 转场期间容器的顶部安全区**尚未就位**
            //（真机实测 `safeAreaInsets.top` 116 ↔ 0 翻转），此时提交 offset 会与转场赛跑：
            // 入口窗口内出现 4 次 animated offset 写入（delta −33/+26/+5.7/−34）
            // ⇒ 用户看到的「重进会话，首次上滑整屏上下弹」。
            // 治法与本因同源：**整个转场期间不提交任何 offset**，转场完成后再执行一次。
            // 转场之外（流式跟随、点按回底等）此闸门不生效，行为不变。
            if let tc = viewController?.transitionCoordinator {
                pendingEntryPin = animated
                tc.animate(alongsideTransition: nil) { [weak self] _ in
                    guard let self, let a = self.pendingEntryPin else { return }
                    self.pendingEntryPin = nil
                    self.scrollToBottomNow(animated: a)
                }
                return
            }
            // Sub-viewport overflowH path: re-evaluate compensation, then pin.
            if applySubViewportCompensation(caller: "scrollToBottom") {
                syncScrollFlags()
                return
            }
            let maxOff = cv.contentSize.height-cv.bounds.height+cv.adjustedContentInset.bottom
            guard maxOff>0 else { return }
            let target = CGPoint(x: 0,y: maxOff)
            if animated {
                isAnimatingScrollToBottom = true
                cv.setContentOffset(target,animated: true)
                DispatchQueue.main.async { [weak self] in self?.syncScrollFlags() }
            } else {
                cv.contentOffset = target
                lastKnownPinned = true
                syncScrollFlags()
            }
        }

        public func syncScrollFlags() {
            guard let vm else { return }
            let nbFlag = isNearBottom()
            if vm.isNearBottom != nbFlag {
                vm.isNearBottom = nbFlag
            }
            let atTop = isAtContentTop()
            if vm.isAtFirstTurn != atTop {
                vm.isAtFirstTurn = atTop
            }
        }

        /// Locate the UITextView descendant
        @MainActor
        func activeSelectableTextView(in cv: UICollectionView) -> UITextView? {
            var found: UITextView? = nil
            func walk(_ view: UIView) {
                if found != nil { return }
                if let tv = view as? UITextView,tv.selectedRange.length>0 {
                    found = tv
                    return
                }
                for sub in view.subviews { walk(sub) }
            }
            walk(cv)
            return found
        }

        @MainActor
        func clearTextSelection(in cv: UICollectionView) {
            cv.window?.endEditing(true)
            UIMenuController.shared.hideMenu()

            func walk(_ view: UIView) {
                if let tv = view as? UITextView {
                    if tv.isFirstResponder { tv.resignFirstResponder() }
                    if let start = tv.position(from: tv.beginningOfDocument,offset: 0) {
                        tv.selectedTextRange = tv.textRange(from: start,to: start)
                    }
                    tv.selectedTextRange = nil
                }
                for sub in view.subviews { walk(sub) }
            }
            walk(cv)
        }

        ///
        @MainActor
        public func captureScrollingTurnScreenshot(userMessageId: UUID,assistantMessageId: UUID?) -> UIImage? {

            guard let cv = viewController?.collectionView,
                  let snapshot = dataSource?.snapshot() else {
                return nil
            }
            let items = snapshot.itemIdentifiers

            guard let startIdx = items.firstIndex(where: {
                if case .wholeMessage(let id) = $0,id == userMessageId { return true }
                return false
            }) else {
                return nil
            }

            let endIdx: Int
            if let assistantMessageId,
               let i = items.lastIndex(where: {
                   if case .assistantFooter(let id) = $0,id == assistantMessageId { return true }
                   return false
               }) {
                endIdx = i
            } else {
                endIdx = startIdx
            }

            guard endIdx >= startIdx else { return nil }

            let savedOffset = cv.contentOffset
            // Suspend the auto-scroll
            let savedScrollMode = self.scrollMode
            let savedClampAfterSessionLoad = self.clampAfterSessionLoad
            self.scrollMode = .userBrowsing
            self.clampAfterSessionLoad = false

            clearTextSelection(in: cv)
            cv.layoutIfNeeded()
            // After clearing the active
            // offY the final canvas.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

            let viewportH = cv.bounds.height
            let bottomMask = max(0,cv.adjustedContentInset.bottom)
            let topMask = max(0,cv.adjustedContentInset.top)
            let navSafetyGap: CGFloat = 10
            let cropTopY = topMask+navSafetyGap
            let usableH = max(1,viewportH-cropTopY-bottomMask)

            do {
                cv.scrollToItem(at: IndexPath(item: startIdx,section: 0),at: .top,animated: false)
                cv.layoutIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

                let estLast = cv.layoutAttributesForItem(at: IndexPath(item: endIdx,section: 0))?.frame.maxY
                    ?? (cv.contentOffset.y+viewportH*3)
                var warmY = cv.contentOffset.y+cropTopY
                var warmCount = 0
                while warmY<estLast && warmCount<200 {
                    warmCount += 1
                    cv.contentOffset = CGPoint(x: 0,y: warmY-cropTopY)
                    cv.layoutIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                    let actual = cv.contentOffset.y+cropTopY
                    if actual+usableH >= estLast { break }
                    if actual <= warmY-0.5 && warmCount>1 { break }
                    warmY = actual+usableH
                }
                cv.layoutIfNeeded()
            }

            // After the warming pass
            // re-anchorY scroll to the user message's measured top. The
            // offY (= bottom of the turn) rather than from the user
            cv.scrollToItem(at: IndexPath(item: startIdx,section: 0),at: .top,animated: false)
            cv.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

            let firstAttrs = cv.layoutAttributesForItem(at: IndexPath(item: startIdx,section: 0))
            let lastAttrs = cv.layoutAttributesForItem(at: IndexPath(item: endIdx,section: 0))
            guard let firstFrame = firstAttrs?.frame,let lastFrame = lastAttrs?.frame else {
                cv.contentOffset = savedOffset
                self.scrollMode = savedScrollMode
                self.clampAfterSessionLoad = savedClampAfterSessionLoad
                return nil
            }
            let turnTopY = firstFrame.minY-10
            let turnBottomEdge = lastFrame.maxY
            let totalH = turnBottomEdge-turnTopY
            // a scroll has placed nextContentY (= turnTopY) at the cropTopY
            // line. If contentOffset.y is far offY from (turnTopY - cropTopY),
            let expectedOffsetY = turnTopY-cropTopY
            let offsetDelta = cv.contentOffset.y-expectedOffsetY
            if abs(offsetDelta)>1 {
                self.clearTextSelection(in: cv)
                let savedGRStates: [(UIGestureRecognizer,Bool)] = (cv.gestureRecognizers ?? []).map { ($0,$0.isEnabled) }
                for (gr,_) in savedGRStates { gr.isEnabled = false }

                cv.setContentOffset(CGPoint(x: 0,y: max(0,expectedOffsetY)),animated: false)
                cv.layoutIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                let pA3 = cv.contentOffset.y // after one runloop hop — drifted means someone wrote it back

                if abs(pA3-expectedOffsetY)>1 {
                    cv.contentOffset = CGPoint(x: 0,y: max(0,expectedOffsetY))
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                }

                for (gr,wasEnabled) in savedGRStates { gr.isEnabled = wasEnabled }
            }
            guard totalH>0 else {
                cv.contentOffset = savedOffset
                self.scrollMode = savedScrollMode
                self.clampAfterSessionLoad = savedClampAfterSessionLoad
                return nil
            }


            let scale = UIScreen.main.scale
            let cvWidth = cv.bounds.width

            let currentStyle = cv.traitCollection.userInterfaceStyle


            let bgResolved = UIColor.systemBackground.resolvedColor(with: cv.traitCollection)

            let savedOverride = cv.overrideUserInterfaceStyle
            cv.overrideUserInterfaceStyle = currentStyle == .dark ? .dark : .light

            let savedCvBg = cv.backgroundColor
            let savedParentBg = cv.superview?.backgroundColor
            cv.backgroundColor = bgResolved
            cv.superview?.backgroundColor = bgResolved

            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            format.preferredRange = .standard
            let finalSize = CGSize(width: cvWidth,height: totalH)
            let bg = bgResolved

            // 1. Scroll so `nextContentY` lands at the `cropTopY` line
            // (= topMask + navSafetyGap from the viewport top).
            // 2. Snapshot the full cv bounds.
            // 3. Crop the snapshot to [cropTopY, cropTopY + sliceH].
            // 4. Blit the crop into the final canvas at dstY.
            // 5. Advance by `usableH`.
            //
            // `cropTopY` is the y-coordinate inside the viewport where the
            // `nextContentY` sits exactly at `cropTopY`, the crop always
            // starts exactly where the previous page's crop ended — no gapH,
            struct PageSlice {
                let snap: UIImage
                let viewportContentY: CGFloat
                let contentStart: CGFloat
                let contentEnd: CGFloat
            }
            var slices: [PageSlice] = []
            var drawnEndY: CGFloat = turnTopY

            func snapshotViewport() -> UIImage {
                let pageSize = cv.bounds.size
                let pageFmt = UIGraphicsImageRendererFormat()
                pageFmt.scale = scale; pageFmt.opaque = true
                pageFmt.preferredRange = .standard
                let pr = UIGraphicsImageRenderer(size: pageSize,format: pageFmt)
                return pr.image { snapCtx in
                    bg.setFill()
                    snapCtx.fill(CGRect(origin: .zero,size: pageSize))
                    cv.drawHierarchy(in: CGRect(origin: .zero,size: pageSize),afterScreenUpdates: true)
                }
            }

            do {
                var nextContentY = turnTopY
                var lastActualY: CGFloat = -.greatestFiniteMagnitude
                var pageCount = 0

                while nextContentY<turnBottomEdge && pageCount<200 {
                    pageCount += 1

                    // Place nextContentY at the cropTopY line in the viewport.
                    let targetOffset = nextContentY-cropTopY
                    cv.contentOffset = CGPoint(x: 0,y: targetOffset)
                    cv.layoutIfNeeded()
                    cv.layer.displayIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                    self.clearTextSelection(in: cv)

                    let actualY = cv.contentOffset.y+cropTopY
                    if actualY <= lastActualY+0.5 && pageCount>1 {
                        break
                    }
                    lastActualY = actualY

                    let pageEndY = min(turnBottomEdge,actualY+usableH)
                    let sliceH = pageEndY-actualY
                    if sliceH <= 0 {
                        break
                    }

                    let snap = snapshotViewport()


                    slices.append(PageSlice(snap: snap,viewportContentY: actualY-cropTopY,
                                            contentStart: actualY,contentEnd: pageEndY))
                    drawnEndY = max(drawnEndY,pageEndY)

                    if pageEndY >= turnBottomEdge { break }
                    nextContentY = actualY+usableH
                }

                // clamping prevented the loop from reaching turnBottomEdge,
                if drawnEndY<turnBottomEdge-0.5 {
                    let maxScrollY = max(0,cv.contentSize.height-cv.bounds.height)
                    cv.contentOffset = CGPoint(x: 0,y: maxScrollY)
                    cv.layoutIfNeeded()
                    cv.layer.displayIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                    self.clearTextSelection(in: cv)

                    let snap = snapshotViewport()
                    let tailContentEnd = min(turnBottomEdge,maxScrollY+cv.bounds.height)
                    slices.append(PageSlice(snap: snap,viewportContentY: maxScrollY,
                                            contentStart: drawnEndY,contentEnd: tailContentEnd))
                    drawnEndY = max(drawnEndY,tailContentEnd)
                }

            }

            let image = renderer(size: finalSize,format: format,bg: bg) { _ in
                for slice in slices {
                    let sliceH = slice.contentEnd-slice.contentStart
                    guard sliceH>0,let cg = slice.snap.cgImage else {
                        continue
                    }
                    let viewportYStart = slice.contentStart-slice.viewportContentY
                    let srcPx = CGRect(
                        x: 0,
                        y: viewportYStart*scale,
                        width: cvWidth*scale,
                        height: sliceH*scale
                    )
                    let dstY = slice.contentStart-turnTopY
                    if let cropped = cg.cropping(to: srcPx) {
                        let dst = CGRect(x: 0,y: dstY,
                                         width: cvWidth,height: sliceH)
                        UIImage(cgImage: cropped,scale: scale,orientation: .up).draw(in: dst)
                    }
                }
            }

            cv.overrideUserInterfaceStyle = savedOverride
            cv.backgroundColor = savedCvBg
            cv.superview?.backgroundColor = savedParentBg

            cv.contentOffset = savedOffset
            cv.layoutIfNeeded()
            self.scrollMode = savedScrollMode
            self.clampAfterSessionLoad = savedClampAfterSessionLoad

            return image
        }

        func renderer(size: CGSize,format: UIGraphicsImageRendererFormat,bg: UIColor,
                              actions: @escaping (UIGraphicsImageRendererContext) -> Void) -> UIImage {
            let r = UIGraphicsImageRenderer(size: size,format: format)
            return r.image { ctx in
                bg.setFill()
                ctx.fill(CGRect(origin: .zero,size: size))
                actions(ctx)
            }
        }

        public func collectionView(_ collectionView: UICollectionView,prefetchItemsAt indexPaths: [IndexPath]) {
            // [2026-09-13 出入口统一 3/3] 预取不再自行算估高、直接写 `heightEntries` ——
            // 那是**第 4 条绕过播种唯一入口**的写路径。改为复用 `seedHeights(.indices:, reason: .initialLoad)`。
            //
            // 原实现有两处口径错误（都是"同一语义各自写一遍"的必然产物）：
            //   ① 宽度取 `maxContentWidth`，而它的唯一构造点是 `ChatView` 传入的 `0`
            //      ⇒ 估高按 0 宽算（文本可用宽被 `max(w-80,100)` 兜到 100）⇒ 系统性虚高，
            //      正是 S1 描述的"虚高帧 ⇒ 手势期收缩被拒"的原料；
            //      其余所有播种路径用的都是 `cv.bounds.width`。
            //   ② 直接写 `.estimated` 且**不写内容键** ⇒ 条目 `key == nil`，
            //      `currentEntry` 判它"信息不足、保守当有效"，内容变化时不会 demote。
            // 走 `seedHeights` 后两者一并消失：宽度同源、内容键同源、缺失判据同源。
            guard let vm, let cv = viewController?.collectionView else { return }
            let messages = snapshotMessages.isEmpty ? vm.messages : snapshotMessages
            seedHeights(.indices(indexPaths.map(\.item)),
                        rows: prevSnapshotIds,
                        messages: messages,
                        width: cv.bounds.width,
                        reason: .initialLoad)
        }

        public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            RowMeasure.isScrolling = true // [B1-5]
            // [2026-11-16 04:00] 键盘展开时的拖动由专用手势接管（见 installKeyboardDismissPan）：
            // 这里不再硬关 isScrollEnabled —— 那会打断手势、键盘"啪"地掉下去（用户实测无动画）。
            // [Scroll][willBeginDragging] 逐次日志已删（每次拖动一条、纯偏移陈述）；
            // 滚动诊断由 ScrollStall / Settle / ChatList.CellMetrics 的异常路径日志承载。
            scrollMode = .userBrowsing
            clampAfterSessionLoad = false
            // should re-anchorY to wherever the user landed, not continue the old
            lastJumpedUserId = nil
            // [P5 2026-09-13] 记下冻结起点（供泄漏兜底判定）。**仅在本就未冻结时写**：
            // 若上一轮冻结已泄漏，这里保持旧起点 ⇒ 宽限期继续累积 ⇒ 兜底能立刻命中，
            // 而不是被本次手势"刷新"成新起点、把泄漏再拖一整轮。
            if freezeStartedAt == nil { freezeStartedAt = CFAbsoluteTimeGetCurrent() }
            viewController?.messageListLayout?.deferSelfSizing = true
            // [2026-09-13 隐患①修复] 清零 settle 期的偏移补偿累积量：该累积必须**只反映本次手势期间**
            // 的变化。真机实证（三个构建均复现）`pendingΣ=+1037.0 applied=1 offset -76.7→960.3`：
            // 1037pt 是更早（offset 在底部一带）累积的，却在之后的 settle 被消费 ⇒ 停手瞬间整屏跳。
            // 清零安全：拖拽开始那一刻屏幕上的内容即用户基准，此前的高度变化**早已反映在画面上**、
            // 无需补偿；本次手势期间的新变化仍在清零后的窗口内照常累积。
            // 本改动**只写 contentOffset、不写高度** ⇒ 最坏是"少补一次"（原地不动），不可能造成内容偏差。
            viewController?.messageListLayout?.clearPendingAboveShift()
            vm?.setStreamingUIUpdatesSuspended(true)
            // [2026-09-13 兜底自足] 兜底原先只挂在 `updateUIViewController`，而它恰恰在
            // 「流式挂起 ⇒ 不再有 @Published 变化 ⇒ SwiftUI 不再重算 body」时不会被调用 ——
            // 那正是泄漏的定义场景。补一条**时间驱动**的第二触发点（幂等、自限，见实现）。
            scheduleFreezeWatchdog()
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView,willDecelerate decelerate: Bool) {
            if !decelerate { RowMeasure.noteScrollEnded() } // [B1-5]
            if !decelerate { lastKnownPinned = isNearBottom(80) }
            if !decelerate {
                settleAfterInteraction(scrollView)
            }
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            RowMeasure.noteScrollEnded() // [B1-5]
            // [2026-11-16] 停止后刷新一次：拖动期最后一次采样可能还没到底。
            lastKnownPinned = isNearBottom(80)
            DispatchQueue.main.async { [weak self] in
                self?.settleAfterInteraction(scrollView)
            }
        }

        /// [2026-11-16] 该属性的存储声明在 Coordinator 类体（MessageCollectionView.swift）；
        /// 扩展里不能放存储属性。这里只做维护：**仅在用户交互期间**更新。
        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.isTracking || scrollView.isDecelerating {
                lastKnownPinned = isNearBottom(80)
            }
            if let vm {
                let nbFlag = isNearBottom()
                if vm.isNearBottom != nbFlag {
                    vm.isNearBottom = nbFlag
                }
                let atTop = isAtContentTop()
                if vm.isAtFirstTurn != atTop { vm.isAtFirstTurn = atTop }
                vm.contentOffsetYSignal.send(scrollView.contentOffset.y)
            }
        }

        public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            isAnimatingScrollToBottom = false
            guard let cv = viewController?.collectionView else { return }
            let maxOff = max(0,cv.contentSize.height-cv.bounds.height+cv.adjustedContentInset.bottom)
            if cv.contentOffset.y>maxOff {
                if !HeightTableProbe.inGrowthWindow {
                    cv.contentOffset.y = maxOff
                }
            }
        }

        public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            scrollMode = .userBrowsing
        }

        func settleAfterInteraction(_ scrollView: UIScrollView) {
            // [P5 2026-09-13] **正在进行新手势时拒绝 settle**。
            //
            // `scrollViewDidEndDecelerating` 里是 `DispatchQueue.main.async { settle }` ——
            // 异步那一跳之间用户完全可能已经重新按下并开始拖动。此时若旧 settle 落地，它会
            //   ① 把 `deferSelfSizing` 置 false ⇒ **在拖动手势中途解冻**（−160pt 收缩抖动会回来）；
            //   ② 按旧基准改写 `contentOffset` ⇒ 与新手势抢方向盘。
            // 拒绝是安全的：本次手势结束时它自己的 `didEndDragging`/`didEndDecelerating` 会再调一次；
            // 万一都没来，`resetLeakedFreezeIfNeeded(_:)` 的宽限期兜底也会补上。
            guard let cvNow = viewController?.collectionView,!cvNow.isTracking else { return }

            // and jittering.
            let atBottom = isWithinBottom(reacquireAutoScrollThreshold)
            if atBottom {
                scrollMode = .autoScrolling
            }
            guard let layout = viewController?.messageListLayout,
                  let cv = viewController?.collectionView else {
                // [P5 2026-09-13] **早退也必须解冻**。解冻两个动作都不依赖 `layout`/`cv`，
                // 而本函数是冻结的**唯一关闭点** —— 任何早退都会让两轴永久滞留
                //（几何不再收缩 ⇒ 拖动手感变"粘"；快照永不上屏 ⇒ 流式内容不显示）。
                // 原先这里直接 `return`，是一个真实的泄漏口。
                viewController?.messageListLayout?.deferSelfSizing = false
                vm?.setStreamingUIUpdatesSuspended(false)
                freezeStartedAt = nil
                AppLogger.shared.warning("[Freeze] settle 早退（layout/cv 缺失）→ 强制解冻两轴", category: "ChatList.Scroll")
                return
            }

            layout.deferSelfSizing = false

            let savedOffset = cv.contentOffset.y
            flushingNow = true
            // [2026-09-12 抖动根因·解除跳动] 视口**上方**的高度变化会 1:1 平移可见内容
            // （解冻后 offset 是数值恢复的），所以原子应用之后必须把该合计值锚回 offset，
            // 否则呈现为「停下瞬间整屏跳一下」。真机实录 aboveΣ = −648.6pt（19 个工具胶囊
            // 各自从兜底 200pt 收缩到真实的 36/39.7pt）。
            let aboveSum = layout.applyDeferredHeights()
            if abs(aboveSum) > 0.5 {
                if !HeightTableProbe.inGrowthWindow {
                    cv.contentOffset.y = savedOffset + aboveSum
                }
            }

            layout.suppressContentOffsetAdjustment = true
            layout.invalidateLayout()
            layout.suppressContentOffsetAdjustment = false

            // 冻结期跳过了测量的单元格，在这里补一次（整段手势只补这一次）。
            if MarkdownTextView.pendingPostFreezeRemeasure {
                MarkdownTextView.pendingPostFreezeRemeasure = false
                reconfigureVisibleCells()
            }
            // [2026-09-12] 上面那次强制重排**关闭了布局自带的 offset 补偿**，所以期间发生的
            // 「视口上方高度变化」没有任何锚定（真机实测 aboveΣ=-183.7pt）⇒ 停手瞬间整屏平移。
            // 这里把这批量一次性锚回，与 `aboveSum`（延后项）相加，两者互不重叠。
            let settleAbove = layout.takePendingAboveShift()
            if abs(settleAbove) > 0.5 {
                if !HeightTableProbe.inGrowthWindow {
                    cv.contentOffset.y = savedOffset + aboveSum + settleAbove
                }
            }
            flushingNow = false


            if scrollMode == .userBrowsing {
                // [P1-4] 原先直接写回 `savedOffset`，把上面算好的 `aboveSum`/`settleAbove`
                // 两笔锚定整体丢弃 ⇒ 视口上方的高度变化会 1:1 平移可见内容 = 松手跳一下。
                // 浏览态同样需要锚定：只补偿"视口上方"的部分，不改变用户当前看的位置语义。
                // [F48] 增长窗口内让位给 layout 的 contentOffsetAdjustment（否则二次补偿）。
                if !HeightTableProbe.inGrowthWindow {
                    cv.contentOffset.y = savedOffset + aboveSum + settleAbove
                }
            }

            vm?.setStreamingUIUpdatesSuspended(false)
            // [P5 2026-09-13] 两轴均已解冻 = 本次冻结结束 ⇒ 清冻结起点，泄漏兜底的宽限期重新起算。
            freezeStartedAt = nil

            if pendingSnapshotFlag {
                DispatchQueue.main.async { [weak self] in
                    self?.flushPendingSnapshotIfNeeded(caller: "settle")
                }
            }

            // 打开「settle 后内容收缩主动 clamp」窗口（见 contentSize KVO 分支）。
            settleJustFinished = true
            DispatchQueue.main.asyncAfter(deadline: .now()+0.5) { [weak self] in
                self?.settleJustFinished = false
            }
        }

        /// 视口顶部锚点（**按身份**，不按数值）。
        ///
        /// 为什么需要它：`.miniClawAttachmentSizeChanged` 的处理会**全表**失效高度。全表失效后
        /// `aboveΣ` 失去意义（"视口上方的高度变化"变成"整表的高度变化"，无法求和），
        /// 而 `contentOffset` 只是个数值 —— 内容总高一变，同一个数值就指向**完全不同的内容**。
        /// 唯一能表达"我在看这里"的东西是**窗口顶部那个 item + 它当时的屏内偏移**。
        struct ViewportTopAnchor {
            let item: MessageListItem
            /// `cell.frame.minY - contentOffset.y`：该 item 相对内容区顶缘的位置（含 inset 语义）。
            let deltaInViewport: CGFloat
        }

        /// 取当前视口顶部的 item 作为锚点。取不到（列表空 / 尚未布局）时返回 nil，调用方跳过锚定。
        func viewportTopAnchor() -> ViewportTopAnchor? {
            guard let cv = viewController?.collectionView,let ds = dataSource else { return nil }
            // 探针取「内容区顶缘略下方」一点：直接取顶缘可能落在区头/间隙上而查不到 item。
            let probeY = cv.contentOffset.y+cv.adjustedContentInset.top+1
            guard let ip = cv.indexPathForItem(at: CGPoint(x: 8,y: probeY)),
                  let item = ds.itemIdentifier(for: ip),
                  let cell = cv.cellForItem(at: ip) else { return nil }
            return ViewportTopAnchor(item: item,deltaInViewport: cell.frame.minY-cv.contentOffset.y)
        }

        /// 把锚点 item 还原到**同一屏内位置**。幂等：item 已不在快照里、或取不到其 frame 时原样返回。
        ///
        /// 命中与否都要打印一次：这条日志是「带图片回复是否还会跳位」的唯一判据。
        func restoreViewportTopAnchor(_ anchor: ViewportTopAnchor?,reason: String) {
            guard let anchor,let cv = viewController?.collectionView,
                  let layout = cv.collectionViewLayout as? MessageListLayout,
                  let ds = dataSource,let ip = ds.indexPath(for: anchor.item) else { return }
            cv.layoutIfNeeded()
            // 优先用真 cell 的 frame；它已离屏时退回布局属性（不物化 cell）。
            let minY: CGFloat
            if let cell = cv.cellForItem(at: ip) {
                minY = cell.frame.minY
            } else if let attrs = layout.layoutAttributesForItem(at: ip) {
                minY = attrs.frame.minY
            } else {
                return
            }
            let maxOffset = max(0,cv.contentSize.height-cv.bounds.height+cv.adjustedContentInset.bottom)
            let target = min(max(minY-anchor.deltaInViewport,-cv.adjustedContentInset.top),maxOffset)
            let before = cv.contentOffset.y
            guard abs(target-before) > 0.5 else {
                return
            }
            if HeightTableProbe.inGrowthWindow {
                return
            }
            cv.contentOffset.y = target
        }

        /// 冻结的关闭判定（2026-09-13 治本后：由**轮询**驱动，滚动回调只是快路径）。
        ///
        /// ⚠️ **它不新增第二条关闭路径** —— 命中后只是**重新触发唯一关闭点**
        /// `settleAfterInteraction`。这样"解冻"依然只有一个出入口：解冻顺带把
        /// `deferredHeights` 应用掉、并把视口上方的高度变化 1:1 锚回 offset
        ///（`aboveSum` + `settleAbove`）。若在这里另写一份"只把两个 bool 置 false"的简化解冻，
        /// 就会出现**收缩不被锚定** ⇒ 可见内容原地跳（这正是 M1/M3 反复修过的东西）。
        ///
        /// 判据 = 「**正在手势或正在减速**」才算合法冻结。这个条件与滚动回调无关，故可轮询；
        /// 宽限期只剩 `0.05s`：用于不与"减速已结束、`didEndDecelerating` 里那次异步 settle
        /// 尚未执行"的正常窗口抢跑（那里只差一次主队列跳转），而不再承担"兜底迟到的量化误差"
        /// —— 后者已由 0.1s 的轮询间隔本身覆盖。
        func resetLeakedFreezeIfNeeded(_ reason: String) {
            guard let cv = viewController?.collectionView else { return }
            guard let started = freezeStartedAt else { return }
            guard !cv.isTracking,!cv.isDecelerating else { return }
            let grace: CFTimeInterval = 0.05
            let elapsed = CFAbsoluteTimeGetCurrent()-started
            guard elapsed > grace else { return }
            settleAfterInteraction(cv)
        }

        /// 冻结的**主关闭路径**（2026-09-13 治本：不再依赖滚动回调）。
        ///
        /// 真机日志实证：`[Freeze] 泄漏兜底` 在 20 分钟内触发 **12 次**，且 elapsed 几乎全是
        /// **~1050ms / ~2100ms** —— 恰为当时轮询间隔（1s）的整数倍 ⇒ 说明**每次拖动后
        /// `settleAfterInteraction` 都没有被滚动回调叫到**，冻结一直挂到兜底把它解开。
        /// 即：`scrollViewDidEndDragging(willDecelerate:true)` 之后 `scrollViewDidEndDecelerating`
        /// 没来（减速被程序化 `setContentOffset` 打断时不保证回调），于是关闭点永远不触发。
        ///
        /// 治本方向：**关闭条件本来就与滚动回调无关** —— 冻结只在「正在手势或正在减速」时合法。
        /// 所以改成**轮询该条件**：一旦观察到 `!isTracking && !isDecelerating`，立即走唯一的
        /// 关闭点 `settleAfterInteraction`。滚动回调降级为"能叫就更快"的**快路径**。
        ///
        /// 轮询间隔 = 冻结的最大残留时间，取 **0.1s**：手指离开后最多 0.1s 解除，人眼不可辨；
        /// 代价仅为冻结期间每 100ms 一次主队列检查（未冻结时本函数根本不排期，零开销）。
        private func scheduleFreezeWatchdog() {
            DispatchQueue.main.asyncAfter(deadline: .now()+0.1) { [weak self] in
                guard let self,self.freezeStartedAt != nil else { return }
                self.resetLeakedFreezeIfNeeded("poll")
                if self.freezeStartedAt != nil { self.scheduleFreezeWatchdog() }
            }
        }

}

// [B6 · 2026-11-24] 这里原有 `#if DEBUG` 的 LayoutHarness（程序化滚动 6 步 ×3 遍，126 行）。
// 证据：唯一入口 `runStage0HarnessOnce()` 全库零调用（`git grep -n runStage0HarnessOnce` 只命中
// 定义处；调用点在 2026-09-17 已注释掉）。它替代不了真实拖动（不置 isTracking/isDragging），
// 留着只会在有人手动调用时把用户视口滚走。


