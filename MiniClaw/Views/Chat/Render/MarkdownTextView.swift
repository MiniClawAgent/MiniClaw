import SwiftUI
import UIKit
import Foundation
import Combine
final class MarkdownTextView: UITextView,UIGestureRecognizerDelegate {
    private var attachmentViews: [UIView] = []
    /// the async refreshAttachViews call was dropped because window was nil at the time.
    var hasUnrenderedAttachments: Bool {
        guard attachmentViews.isEmpty else { return false }
        let storage = textStorage
        var found = false
        storage.enumerateAttribute(.attachment,in: NSRange(location: 0,length: storage.length),options: []) { value,_,stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }
    var hasScheduledRecoveryForCurrentContent = false

    var onCopyScreenshot: (() -> Void)?

    /// `rebuildAttachViews()` per callback multiplies the cost N×; instead
    private var pendingMathRefresh = false

    /// Schedule at most one `rebuildAttachViews()` per runloop tick from
    func scheduleMathCoalesce() {
        guard !pendingMathRefresh else { return }
        pendingMathRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingMathRefresh = false
            self.rebuildAttachViews()
        }
    }

    func resetAttachmentRecovery() {
        hasScheduledRecoveryForCurrentContent = false
    }

    var needsAttachmentRecovery: Bool {
        let storage = textStorage

        var expected = 0
        storage.enumerateAttribute(.attachment,in: NSRange(location: 0,length: storage.length),options: []) { value,_,_ in
            if value != nil { expected += 1 }
        }

        guard expected>0 else { return false }

        if attachmentViews.count != expected {
            return true
        }

        if attachmentViews.contains(where: { $0.superview !== self }) {
            return true
        }

        return false
    }

    private var attachmentViewMap: [ObjectIdentifier: UIView] = [:]

    /// Fingerprint of the last successful refreshAttachViews invocation.
    private var lastUAVStorageLen: Int = -1
    private var lastUAVWidth: CGFloat = -1
    private var lastUAVViewCount: Int = -1
    /// at the moment of the last successful `refreshAttachViews` pass.
    /// rows. See the entry-block dedup in `refreshAttachViews` for the
    private var lastUAVTableGenSum: UInt64 = 0
    /// (new attachment object but same visual position). Allows `updateExistingAttachView` instead of full rebuild.
    var codeBlockViewCache: [Int: UIView] = [:]
    private var lastLayoutWidth: CGFloat = 0
    var lastComputedHeight: CGFloat = 0

    /// `invalidateCellSizeIfChanged` to skip the costly sizeThatFits + collection
    /// [2026-09-13 指纹统一] 原为 `lastSizedStorageLen: Int = -1`（只比 `textStorage.length`）。
    /// 等长改写（长度不变、内容不同）会被判"未变" ⇒ 返回陈旧高度。改用 `ContentFingerprint`
    /// （长度 + FNV-1a 全量哈希，恒不为 0，故 `0` 作"未设置"哨兵）。
    private var lastSizedStorageFingerprint: Int = 0
    private var lastSizedWidth: CGFloat = -1
    private var lastSizedTableGenSum: UInt64 = 0
    var rawMarkdown: String = ""

    #if DEBUG
    /// [F11] 稳定态探针用的块 id（由 `MarkdownView` 注入），只用于日志。
    var debugBlockId: UUID?

    /// [F13] `tvContentH` 的算法摊开：把参与取值的每个量都打出来（每实例一次）。
    var tvhDumpDone = false
    func dumpTVH(tag: String) {
        guard !tvhDumpDone else { return }
        tvhDumpDone = true
        guard rawMarkdown.contains("|---|") else { return }
        let lm = layoutManager
        lm.ensureLayout(for: textContainer)
        let used = lm.usedRect(for: textContainer).height
        var nLines = 0
        let glyphs = lm.numberOfGlyphs
        if glyphs > 0 {
            lm.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: glyphs)) { _, _, _, _, _ in
                nLines += 1
            }
        }
        let fits = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        let inset = textContainerInset.top + textContainerInset.bottom
        AppLogger.shared.warn(String(format: "[TVH] blk=%@ tag=%@ contentSize=%.1f bounds=%.1f container=%.1f inset=%.1f thatFits=%.1f usedRect=%.1f nLines=%d frameH=%.1f",
            String(debugBlockId?.uuidString.prefix(8) ?? "?"), tag, contentSize.height, bounds.height,
            textContainer.size.height, inset, fits, used, nLines, frame.height), category: "RenderProbe")
    }

    /// [F12] 表格块的行片段 dump（每个视图实例只打一次），与引擎侧 `[LineE]` 对齐。
    var lineDumpDone = false
    func dumpTableLines(tag: String) {
        guard !lineDumpDone else { return }
        lineDumpDone = true
        guard rawMarkdown.contains("|---|") else { return }
        let lm = layoutManager
        lm.ensureLayout(for: textContainer)
        var gi = 0, lines = 0
        while gi < lm.numberOfGlyphs, lines < 12 {
            var r = NSRange()
            let rect = lm.lineFragmentRect(forGlyphAt: gi, effectiveRange: &r)
            AppLogger.shared.warn(String(format: "[LineR] blk=%@ tag=%@ i=%d y=%.1f h=%.1f len=%d n=%d",
                String(debugBlockId?.uuidString.prefix(8) ?? "?"), tag, gi, rect.minY, rect.height, r.length, lm.numberOfGlyphs),
                category: "RenderProbe")
            gi = NSMaxRange(r)
            lines += 1
        }
    }

    /// [F11] 稳定态**只读**探针：不排期布局、不改几何，只把当前几何打出来。
    /// 用途：区分「首帧瞬态（下一帧会自己好）」与「稳定态真裁切」。
    func emitStableProbe(offsetTag: CGFloat) {
        var cellH: CGFloat = -1
        var cellRef: SelfSizingCell?
        var v: UIView? = superview
        while let cur = v {
            if let cell = cur as? SelfSizingCell {
                cellH = cell.frame.height
                cellRef = cell
                break
            }
            v = cur.superview
        }
        guard cellH > 1, let cellRef else { return }
        // [F14] 与 `[TruncL]` 同一口径：需要的排版高 = usedRect + inset，不看 contentSize/frame。
        layoutManager.ensureLayout(for: textContainer)
        let need = layoutManager.usedRect(for: textContainer).height
            + textContainerInset.top + textContainerInset.bottom
        let tvH = need
        let clipped = need > cellRef.contentView.bounds.height + 0.5
        let head = String(rawMarkdown
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .prefix(40))
        let blk = String(debugBlockId?.uuidString.prefix(8) ?? "?")
        let cellShort = cellH < tvH - 0.5
        AppLogger.shared.warn(String(format: "[Stable] blk=%@ off=%.0f need=%.1f cellH=%.1f cellShort=%d clipped=%d md=%@",
            blk, offsetTag, tvH, cellH, cellShort ? 1 : 0, clipped ? 1 : 0, head),
            category: "RenderProbe")
        dumpTableLines(tag: String(format: "tv=%.1f", tvH))
        dumpTVH(tag: tvH > 160 ? "bad" : "ok")
    }
    #endif

    /// Set while `rebuildAttachViews` is executing. Same-runloop re-entry
    private var isRefreshingAttachments = false
    /// Set while `invalidateCellSizeIfChanged` is executing. The collection-view
    /// `preferredLayoutAttributesFitting` → `sizeThatFits` → `invalidateCellSizeIfChanged`.
    private var isInvalidatingCellSize = false
    /// [2026-11-15 流式掉帧] 测量节流：流式期每条 chunk 都会走到 `sizeThatFits`，
    /// 而 TextKit 全量排版是 O(文本长度) ⇒ 长回复累计 O(n²)（真机日志：一次长回复
    /// 105 次 INVALIDATE，delta 中位数 244pt、最大 2457pt）。
    /// 这里把测量合并到最多 ~12 次/秒，并保证**最后一条**内容一定被测量（尾随任务）。
    /// 代价：内容最多晚 80ms 反映到高度上，肉眼不可见。
    private var lastMeasureAt: CFTimeInterval = 0
    private var pendingMeasureWork: DispatchWorkItem?
    /// 冻结期（拖动/减速）跳过测量的单元格，由 settle 统一补测一次。
    ///
    /// 为什么不用 0.6s 重试：真机日志（20:21）显示一次拖动内 `[DeferRetry]` 出现 **311 次**，
    /// 而 `stfMs` 峰值 **467ms/秒** —— 重试风暴本身就是卡顿源。改为"冻结期零测量 +
    /// settle 后一次性 reconfigure"，把整段手势的测量成本压成 1 次。
    static var pendingPostFreezeRemeasure = false
    /// Armed when a REAL height change was
    /// skipped. Guarantees one post-settle retry of invalidateCellSizeIfChanged
    private var pendingDeferredRemeasure = false
    // [2026-09-14 删死代码] 这里原有 `hasImageAttachmentCached`（枚举 textStorage 找 ImageAttachment），
    // 全库零引用：唯一的同类判据是 `invalidateCellSizeIfChanged` 里的局部闭包，而那个闭包已随
    // 「放行增长」一起删除（增长不再需要图片例外）。"defer 例外判定"这层语义整体消失。
    /// arm 一次性 0.6s 延迟重测（幂等：飞行中不重复 arm）。
    ///
    /// [2026-09-14 观测补盲] 本机制此前**完全没有探针** —— 它是"冻结期拒绝收缩"的配套重试，
    /// 唯一调用点是下方 `delta < 0` 分支，拖动期每次收缩都会 arm 一次；真机上既看不到它被 arm
    /// 了几次，也看不到飞出时是否仍在冻结，于是无法判断这个 0.6s 心跳到底是负担还是背景噪声。
    /// 补三个计数器 + 两条日志（纯观测，不改任何行为）。
    // [2026-09-14 计数口径修复] 计数器必须是**进程级**的：`MarkdownTextView` **每个 cell 一个实例**，
    // 实例存储会让计数在每个视图里从 1 重来（真机实录：9 条 `FIRST-MEASURE SKIP`，而日志里的 `#`
    // 只涨到 2 ⇒ 按 `#` 读会严重少算）。
    // 写法：`static` 存储 + **实例计算属性**（get/set 代理）⇒ 调用点 `x &+= 1` 与 `"#\(x)"` 零改动。
    // 线程：`MarkdownTextView` 是 `UITextView` 子类（@MainActor），故 static var 天然主线程隔离。
    private static var _deferredRemeasureArmCount = 0
    private static var _deferredRemeasureFireCount = 0
    private static var _deferredRemeasureCoalescedCount = 0
    private static var _firstMeasureSkipCount = 0

    private var deferredRemeasureArmCount: Int {
        get { Self._deferredRemeasureArmCount }
        set { Self._deferredRemeasureArmCount = newValue }
    }
    private var deferredRemeasureFireCount: Int {
        get { Self._deferredRemeasureFireCount }
        set { Self._deferredRemeasureFireCount = newValue }
    }
    private var deferredRemeasureCoalescedCount: Int {
        get { Self._deferredRemeasureCoalescedCount }
        set { Self._deferredRemeasureCoalescedCount = newValue }
    }
    /// 首测早退（`previousHeight <= 0` 且 cell 现值与实测差 ≤8pt）的静默跳过次数。
    /// 见该分支处的说明：这条早退跳过几何刷新但语义自洽，此前无任何观测。
    private var firstMeasureSkipCount: Int {
        get { Self._firstMeasureSkipCount }
        set { Self._firstMeasureSkipCount = newValue }
    }

    private func scrollPhaseTagForProbe() -> String {
        guard let cv = findCollectionView() else { return " idx=-1 scroll=none" }
        let phase = cv.isDragging ? "drag" : (cv.isDecelerating ? "decel" : "idle")
        // [2026-09-14 归属补全] 带上 idx。本文件的探针原先**没有归属字段**，于是
        //「某个特定块是否在反复 arm / 反复首测跳过」这类问题答不了（只能靠 storage=/newH= 反推）。
        // 写法与 `MessageListInfrastructure.traceSet` 的 idxTag 同源。
        let idx = (findCell() as? SelfSizingCell).flatMap { cv.indexPath(for: $0)?.item }
        return " idx=\(idx.map(String.init) ?? "-1") scroll=\(phase)"
    }
    /// 合并尾随测量：80ms 窗口内多次内容变化只触发一次 `sizeThatFits`。
    private func scheduleTrailingMeasure(after delay: TimeInterval) {
        guard pendingMeasureWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingMeasureWork = nil
            self.invalidateCellSizeIfChanged()
        }
        pendingMeasureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, 0.01), execute: work)
    }

    private func armDeferredRemeasure() {
        guard !pendingDeferredRemeasure else {
            deferredRemeasureCoalescedCount &+= 1
            return
        }
        pendingDeferredRemeasure = true
        deferredRemeasureArmCount &+= 1
        // 用 `warning` 而非 `info`：`log()` 对 warn 及以上**立即 flushPending**，
        // 从而免疫"尾部不足 32 行且此后无调用 ⇒ 滞留内存"这一残留风险（info 走攒批）。
        // 两条都极低频（仅收缩期 arm / 0.6s 后飞一次），不会刷屏。
        cellSizeLogger.warning("[DeferRetry] ARMED #\(deferredRemeasureArmCount) coalesced=\(deferredRemeasureCoalescedCount) lastH=\(String(format: "%.1f", lastComputedHeight)) storage=\(textStorage.length) scroll=\(scrollPhaseTagForProbe())")
        DispatchQueue.main.asyncAfter(deadline: .now()+0.6) { [weak self] in
            guard let self else { return }
            self.pendingDeferredRemeasure = false
            self.deferredRemeasureFireCount &+= 1
            let layout = self.findCollectionView()?.collectionViewLayout as? MessageListLayout
            cellSizeLogger.warning("[DeferRetry] FIRE #\(self.deferredRemeasureFireCount) stillDeferred=\((layout?.deferSelfSizing ?? false) ? 1 : 0) lastH=\(String(format: "%.1f", self.lastComputedHeight)) storage=\(self.textStorage.length) scroll=\(self.scrollPhaseTagForProbe())")
            self.invalidateCellSizeIfChanged()
        }
    }
    private var reentryGuardHits: Int = 0


    /// Set when `rebuildAttachViews` was dropped because the view was
    ///
    /// `window != nil` guard at the top of `rebuildAttachViews` the
    private var pendingRefreshAfterWindowAttach = false

    init() {
        // [B6] 栈装配走唯一工厂 `RowTextHost`（`MiniClawLayoutManager` 只许在那里 new）。
        // 本宿主自己的差异（连续布局开关、内边距、手势）留在下面按需配置。
        let stack = RowTextHost.makeStack()
        let layoutManager = stack.layoutManager
        let textContainer = stack.container

        super.init(frame: .zero,textContainer: textContainer)

        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        // [Fix 2026-09-14 「流式期间尾部不显示」根治 · 社区标准做法]
        // `UITextView` **默认开启**非连续布局（Apple 文档写默认 false，实际是 true；见 WWDC2018
        // 《TextKit 最佳做法》：UITextView 默认启用、且禁用滚动时它本不生效）。
        // 非连续布局下 TextKit 只保证"用得着的部分"被排版 ⇒ `glyphRange(forBoundingRect:)` /
        // `ensureLayout(forCharacterRange:)` 可能只覆盖**部分**文本 ⇒ **尾部既不参与排版、
        // 也不被绘制**（真机签名：`glyphs=160 visEnd=77`，而存储与 cell 高度都正常 = 尾部就是画不出来）。
        // 这是 iOS7 以来 UITextView 的著名坑，标准解法就是关掉它 —— 自定义测量/绘制/流式追加的
        // TextKit 栈**必须**连续布局，否则任何按字形范围取值的逻辑都不可靠。
        layoutManager.allowsNonContiguousLayout = false
        //
        textContainerInset = UIEdgeInsets(top: 4,left: 0,bottom: 4,right: 0)
        backgroundColor = .clear
        textContainer.lineBreakMode = .byWordWrapping
        contentInset = .zero
        clipsToBounds = true
        textDragInteraction?.isEnabled = false
        linkTextAttributes = [
            .foregroundColor: MarkdownTheme().linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]

        let codeTap = UITapGestureRecognizer(target: self,action: #selector(handleInlineCodeTap(_:)))
        codeTap.delegate = self
        addGestureRecognizer(codeTap)
        inlineCodeTapGesture = codeTap

        // A non-cancelling,
        let tracker = UILongPressGestureRecognizer(target: self,action: #selector(handleSelectionDragTrack(_:)))
        tracker.minimumPressDuration = 0
        tracker.cancelsTouchesInView = false
        tracker.delaysTouchesBegan = false
        tracker.delaysTouchesEnded = false
        tracker.delegate = self
        addGestureRecognizer(tracker)
        selectionDragTracker = tracker
    }

    // iOS 16 ONLY: UITextView attaches a built-in
    override func addInteraction(_ interaction: any UIInteraction) {
        if #unavailable(iOS 17.0),interaction is UIContextMenuInteraction {
            return
        }
        super.addInteraction(interaction)
    }

    private weak var selectionDragTracker: UILongPressGestureRecognizer?

    private weak var inlineCodeTapGesture: UITapGestureRecognizer?
    var onTapBlank: ((CGPoint) -> Void)?

    private var hadSelection = false
    ///
    private var prevSelStartOffset: Int?
    private var prevSelEndOffset: Int?

    func refreshSelectionState() {
        let hasSelection = selectedTextRange.map { !$0.isEmpty } ?? false
        let cv = findCollectionView()
        if hasSelection != hadSelection {
            hadSelection = hasSelection
            cv?.hasActiveTextSelection = hasSelection
        }
        // On every selection
        guard let cv else { return }
        guard hasSelection,let range = selectedTextRange else {
            prevSelStartOffset = nil
            prevSelEndOffset = nil
            cv.stopSelectionAutoScroll()
            return
        }
        let startOff = offset(from: beginningOfDocument,to: range.start)
        let endOff = offset(from: beginningOfDocument,to: range.end)
        let draggingEnd: UITextPosition
        if let pe = prevSelEndOffset,endOff != pe {
            draggingEnd = range.end
        } else if let ps = prevSelStartOffset,startOff != ps {
            draggingEnd = range.start
        } else {
            draggingEnd = range.end
        }
        prevSelStartOffset = startOff
        prevSelEndOffset = endOff
        // Remember which handle
        draggingHandleIsEnd = (draggingEnd === range.end)
    }

    private var draggingHandleIsEnd = true

    /// view's edge auto-scroll off it.
    @objc private func handleSelectionDragTrack(_ g: UILongPressGestureRecognizer) {
        guard let cv = findCollectionView() else { return }
        switch g.state {
        case .began,.changed:
            let hasSelection = selectedTextRange.map { !$0.isEmpty } ?? false
            guard hasSelection else { cv.stopSelectionAutoScroll(); return }
            let touchPoint = g.location(in: cv)
            cv.onAutoScrollStep = { [weak self,weak cv] pt in
                guard let self,let cv else { return }
                self.extendSelectionToPoint(pointInCollectionView: pt,cv: cv)
            }
            cv.updateSelectionAutoScroll(touchPoint: touchPoint)
        case .ended,.cancelled,.failed:
            cv.onAutoScrollStep = nil
            cv.stopSelectionAutoScroll()
        default:
            break
        }
    }

    private func extendSelectionToPoint(pointInCollectionView pt: CGPoint,cv: NoAnimationCollectionView) {
        // Convert the REAL touch point
        let pointInSelf = cv.convert(pt,to: self)
        guard let touchPos = closestPosition(to: pointInSelf),
              let current = selectedTextRange else { return }
        let newRange: UITextRange?
        if draggingHandleIsEnd {
            newRange = textRange(from: current.start,to: touchPos)
        } else {
            newRange = textRange(from: touchPos,to: current.end)
        }
        guard let r = newRange,!r.isEmpty else { return }
        // Skip the write when the range
        if let cur = selectedTextRange,
           compare(cur.start,to: r.start) == .orderedSame,
           compare(cur.end,to: r.end) == .orderedSame {
            return
        }
        selectedTextRange = r
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let cv = findCollectionView()
        cv?.offsetLocked = true
        let result = super.becomeFirstResponder()
        cv?.offsetLocked = false
        return result
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let cv = findCollectionView()
        cv?.offsetLocked = true
        let result = super.resignFirstResponder()
        cv?.offsetLocked = false
        if hadSelection {
            hadSelection = false
            cv?.hasActiveTextSelection = false
        }
        // Losing focus ends any
        prevSelStartOffset = nil
        prevSelEndOffset = nil
        cv?.stopSelectionAutoScroll()
        return result
    }

    private func findCell() -> UICollectionViewCell? {
        var view: UIView? = superview
        while let v = view {
            if let cell = v as? UICollectionViewCell { return cell }
            view = v.superview
        }
        return nil
    }

    @objc private func handleInlineCodeTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let point = gesture.location(in: self)
        let windowPoint = self.convert(point,to: nil)

        for subview in attachmentViews {
            if subview.frame.contains(point) {
                tapLogger.debug("[tap] hit attachment view at \(String(format: "%.0f,%.0f", point.x, point.y)) — ignored")
                return
            }
        }

        var fraction: CGFloat = 0
        let charIndex = layoutManager.characterIndex(
            for: point,
            in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: &fraction
        )

        let isBeyondText = charIndex >= textStorage.length
        let isInGlyphRect: Bool
        if !isBeyondText {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
            let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex,effectiveRange: nil)
            isInGlyphRect = lineRect.contains(point)
        } else {
            isInGlyphRect = false
        }
        let isBlankArea = isBeyondText || !isInGlyphRect

        tapLogger.debug("[tap] point=\(String(format: "%.0f,%.0f", point.x, point.y)) charIdx=\(charIndex) len=\(textStorage.length) fraction=\(String(format: "%.2f", fraction)) inGlyph=\(isInGlyphRect) isBlank=\(isBlankArea) hasOnTapBlank=\(onTapBlank != nil)")

        if isBlankArea {
            if let onTapBlank {
                tapLogger.debug("[tap] blank area → calling onTapBlank windowPt=\(String(format: "%.0f,%.0f", windowPoint.x, windowPoint.y))")
                onTapBlank(windowPoint)
            } else {
                tapLogger.debug("[tap] blank area but no onTapBlank handler")
            }
            return
        }

        if let codeText = textStorage.attribute(.inlineCodeText,at: charIndex,effectiveRange: nil) as? String {
            tapLogger.debug("[tap] inline code → copy")
            UIPasteboard.general.string = codeText
            showCopyFeedback(at: charIndex)
            return
        }

        let isLink = textStorage.attribute(.link,at: charIndex,effectiveRange: nil) != nil
        tapLogger.debug("[tap] on text content (link=\(isLink)) — not handled")
    }

    private let tapLogger = AppLogger(category: "MarkdownTap")

    private func showCopyFeedback(at charIndex: Int) {
        var effectiveRange = NSRange()
        guard textStorage.attribute(.inlineCodeText,at: charIndex,effectiveRange: &effectiveRange) != nil else { return }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: effectiveRange,actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange,in: textContainer)

        let flash = UIView(frame: rect.insetBy(dx: -2,dy: -1))
        flash.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.18)
        flash.layer.cornerRadius = 4
        flash.isUserInteractionEnabled = false
        addSubview(flash)

        let toast = UILabel()
        toast.text = "Copied"
        toast.font = .systemFont(ofSize: 11,weight: .medium)
        toast.textColor = .white
        toast.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toast.textAlignment = .center
        toast.layer.cornerRadius = 4
        toast.clipsToBounds = true
        toast.sizeToFit()
        toast.frame.size.width += 12
        toast.frame.size.height += 4
        toast.center = CGPoint(x: rect.midX,y: rect.minY-toast.frame.height/2-4)
        if toast.frame.minX<0 { toast.frame.origin.x = 0 }
        if toast.frame.maxX>bounds.width { toast.frame.origin.x = bounds.width-toast.frame.width }
        toast.alpha = 0
        addSubview(toast)

        UIView.animate(withDuration: 0.15) { toast.alpha = 1 }
        UIView.animate(withDuration: 0.3,delay: 0.8,options: []) {
            flash.alpha = 0
            toast.alpha = 0
        } completion: { _ in
            flash.removeFromSuperview()
            toast.removeFromSuperview()
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == self.panGestureRecognizer {
            let location = gestureRecognizer.location(in: self)
            for subview in attachmentViews {
                if subview.frame.contains(location) {
                    if let codeTV = findCodeTV(in: subview),codeTV.isScrollEnabled {
                        let vel = self.panGestureRecognizer.velocity(in: self)
                        if abs(vel.x)>abs(vel.y) {
                            return false
                        }
                    }
                }
            }
        }
        if gestureRecognizer === inlineCodeTapGesture {
            if let sel = selectedTextRange,!sel.isEmpty { return false }
            let point = gestureRecognizer.location(in: self)
            for subview in attachmentViews {
                if subview.frame.contains(point) { return false }
            }
            let idx = layoutManager.characterIndex(for: point,in: textContainer,fractionOfDistanceBetweenInsertionPoints: nil)
            let isBeyondText = idx >= textStorage.length
            let isInGlyphRect: Bool
            if !isBeyondText {
                let gi = layoutManager.glyphIndexForCharacter(at: idx)
                let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: gi,effectiveRange: nil)
                isInGlyphRect = lineRect.contains(point)
            } else {
                isInGlyphRect = false
            }
            let isBlankArea = isBeyondText || !isInGlyphRect
            if isBlankArea { return onTapBlank != nil }
            if textStorage.attribute(.link,at: idx,effectiveRange: nil) != nil { return false }
            if textStorage.attribute(.inlineCodeText,at: idx,effectiveRange: nil) != nil { return true }
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // The selection-drag
        if gestureRecognizer === selectionDragTracker || otherGestureRecognizer === selectionDragTracker {
            return true
        }
        if gestureRecognizer === inlineCodeTapGesture {
            return otherGestureRecognizer is UITapGestureRecognizer
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === inlineCodeTapGesture,
           otherGestureRecognizer is UILongPressGestureRecognizer {
            // The
            if otherGestureRecognizer === selectionDragTracker { return false }
            return true // a real long press must fail before our tap can begin
        }
        return false
    }

    private func findCodeTV(in view: UIView) -> UITextView? {
        for sub in view.subviews {
            if let tv = sub as? UITextView { return tv }
            if let found = findCodeTV(in: sub) { return found }
        }
        return nil
    }

    @available(*,unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func canPerformAction(_ action: Selector,withSender sender: Any?) -> Bool {
        let blocked: Set<String> = ["paste:", "cut:", "delete:", "_addShortcut:"]
        if blocked.contains(NSStringFromSelector(action)) {
            return false
        }
        let actionName = NSStringFromSelector(action)
        if actionName.localizedCaseInsensitiveContains("image") {
            return false
        }
        if action == #selector(copyMarkdown(_:))
            || action == #selector(copyRichText(_:))
            || action == #selector(copyScreenshotFromMenu(_:)) {
            return true
        }
        if action == #selector(addSelectionToChatInput(_:)) {
            return selectedRange.length>0
        }
        return super.canPerformAction(action,withSender: sender)
    }

    /// via the `chatInputAppendRequested` notification. ChatView listens
    /// and routes to `MessageListModel.appendToInputText`, which handles the
    @objc func addSelectionToChatInput(_ sender: Any?) {
        guard selectedRange.length>0,
              let range = Range(selectedRange,in: text) else {
            // 运行时打点(2026-08-13):菜单点击但无选中文本。
            AppLogger.shared.warning("[MENU] addSelectionToChatInput 无选中文本 selectedRange.length=\(selectedRange.length)", category: "ChatInputInject")
            return
        }
        let snippet = String(text[range])
        // 运行时打点(2026-08-13):菜单点击成功,发通知前记录选中片段。
        AppLogger.shared.info("[MENU] 点击「添加到输入框」选中 \(snippet.count) 字:\(snippet.prefix(40))", category: "ChatInputInject")
        NotificationCenter.default.post(
            name: .chatInputAppendRequested,
            object: nil,
            userInfo: ["text": snippet]
        )
        resignFirstResponder()
    }

    @objc func copyMarkdown(_ sender: Any?) {
        // Normalize LaTeX delimiters to the
        var md = rawMarkdown
        md = md.replacingOccurrences(of: "\\(", with: "$")
        md = md.replacingOccurrences(of: "\\)", with: "$")
        md = md.replacingOccurrences(of: "\\[", with: "$$")
        md = md.replacingOccurrences(of: "\\]", with: "$$")
        UIPasteboard.general.string = md
    }

    override func copy(_ sender: Any?) {
        let range = selectedRange.length>0 ? selectedRange : NSRange(location: 0,length: attributedText.length)
        UIPasteboard.general.string = plainTextWithTabs(in: range)
    }

    @objc func copyScreenshotFromMenu(_ sender: Any?) {
        onCopyScreenshot?()
    }

    // MARK: - MiniClaw TTS menu actions

    /// Read the WHOLE reply from the start via the MiniClaw TTS stack
    var onReadAloud: (() -> Void)?
    /// Speak an arbitrary text snippet via the MiniClaw TTS stack (vm.speakText).
    var onSpeakText: ((String) -> Void)?

    @objc func readReplyFromMenu(_ sender: Any?) {
        onReadAloud?()
    }

    @objc func readSelectionFromMenu(_ sender: Any?) {
        guard selectedRange.length>0 else { return }
        // plainTextWithTabs expands table/math attachments into speakable text.
        onSpeakText?(plainTextWithTabs(in: selectedRange))
    }

    @objc func copyRichText(_ sender: Any?) {
        let range = selectedRange.length>0 ? selectedRange : NSRange(location: 0,length: attributedText.length)
        let subAttr = attributedText.attributedSubstring(from: range)
        if let rtfData = try? subAttr.data(from: NSRange(location: 0,length: subAttr.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            UIPasteboard.general.setData(rtfData, forPasteboardType: "public.rtf")
        }
        UIPasteboard.general.string = plainTextWithTabs(in: range)
    }

    func plainTextWithTabs(in range: NSRange) -> String {
        let attr = attributedText ?? NSAttributedString()
        guard range.location >= 0,NSMaxRange(range) <= attr.length else {
            return attr.string
        }
        var out = ""
        attr.enumerateAttribute(.attachment,in: range,options: []) { value,subRange,_ in
            if let table = value as? TableAttachment {
                out += table.plainText()
            } else if let math = value as? MathAttachment {
                // Emit LaTeX with $...$ / $$...$$.
                if math.isBlock {
                    out += "$$\(math.latex)$$"
                } else {
                    out += "$\(math.latex)$"
                }
            } else {
                out += (attr.string as NSString).substring(with: subRange)
            }
        }
        // Strip the invisible spacers the markdown
        return out
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200A}", with: "")
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        // Remove the SYSTEM speech menu ("Speak…"
        // / "Spell") — it reads with the OS voice, bypassing the MiniClaw TTS
        builder.remove(menu: .speech)
        let copyMd = UICommand(
            title: String(localized: "Copy Markdown"),
            image: UIImage(systemName: "text.quote"),
            action: #selector(copyMarkdown(_:))
        )
        let copyRtf = UICommand(
            title: String(localized: "Copy Rich Text"),
            image: UIImage(systemName: "doc.richtext"),
            action: #selector(copyRichText(_:))
        )
        var extras: [UIMenuElement] = [copyMd,copyRtf]
        // MiniClaw-owned read-aloud entries. "Read
        if selectedRange.length>0,onSpeakText != nil {
            extras.append(UICommand(
                title: String(localized: "Read Selection"),
                image: UIImage(systemName: "speaker.wave.1"),
                action: #selector(readSelectionFromMenu(_:))
            ))
        }
        if onReadAloud != nil {
            extras.append(UICommand(
                title: String(localized: "Read from Start"),
                image: UIImage(systemName: "speaker.wave.2"),
                action: #selector(readReplyFromMenu(_:))
            ))
        }
        let extrasMenu = UIMenu(title: "", options: .displayInline, children: extras)
        builder.insertSibling(extrasMenu,afterMenu: .standardEdit)
        if selectedRange.length>0 {
            let addToInput = UIMenu(title: "", options: .displayInline, children: [
                UICommand(
                    title: String(localized: "Add to Chat Input"),
                    image: UIImage(systemName: "text.insert"),
                    action: #selector(addSelectionToChatInput(_:))
                )
            ])
            builder.insertSibling(addToInput,afterMenu: .standardEdit)
        }
    }

    private var selectionAnchor: Int?

    ///
    ///
    override func touchesBegan(_ touches: Set<UITouch>,with event: UIEvent?) {
        guard let touch = touches.first else {
            super.touchesBegan(touches,with: event)
            return
        }

        let point = touch.location(in: self)
        let glyphIndex = layoutManager.glyphIndex(for: point,in: textContainer,fractionOfDistanceThroughGlyph: nil)
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let isShift = event?.modifierFlags.contains(.shift) == true

        if !isShift,
           charIndex<textStorage.length,
           textStorage.attribute(.link,at: charIndex,effectiveRange: nil) != nil {
            super.touchesBegan(touches,with: event)
            return
        }

        if isShift {
            let anchor = selectionAnchor ?? selectedRange.location
            let newStart = min(anchor,charIndex)
            let newEnd = max(anchor,charIndex)
            selectedRange = NSRange(location: newStart,length: newEnd-newStart)
            if selectionAnchor == nil { selectionAnchor = anchor }
            return
        }

        selectionAnchor = nil

        let sel = selectedRange
        guard sel.length>0 else {
            super.touchesBegan(touches,with: event)
            return
        }

        let selEnd = sel.location+sel.length
        let isInOrAtEdge = NSLocationInRange(charIndex,sel) || charIndex == selEnd

        if isInOrAtEdge {
            super.touchesBegan(touches,with: event)
            return
        }

        let selGlyphRange = layoutManager.glyphRange(forCharacterRange: sel,actualCharacterRange: nil)
        let selRect = layoutManager.boundingRect(forGlyphRange: selGlyphRange,in: textContainer)
        let handleMargin: CGFloat = 44
        if selRect.insetBy(dx: -handleMargin,dy: -handleMargin).contains(point) {
            super.touchesBegan(touches,with: event)
            return
        }

        selectedRange = NSRange(location: charIndex,length: 0)
        resignFirstResponder()
    }

    func clearAllAttachViews() {
        for view in attachmentViews { view.removeFromSuperview() }
        attachmentViews.removeAll()
        attachmentViewMap.removeAll()
        codeBlockViewCache.removeAll()
        // Reset dedupe fingerprint so the next refreshAttachViews fully runs.
        lastUAVStorageLen = -1
        lastUAVWidth = -1
        lastUAVViewCount = -1
    }

    func refreshAttachViews() {
        let storage = self.textStorage
        if storage.length == lastUAVStorageLen,
           abs(self.textContainer.size.width-lastUAVWidth)<0.5,
           !attachmentViewMap.isEmpty,
           attachmentViewMap.count == lastUAVViewCount {
            // `refreshAttachViews` to return early without rebuilding
            var allMapped = true
            var currentTableGenSum: UInt64 = 0
            storage.enumerateAttribute(.attachment,in: NSRange(location: 0,length: storage.length),options: []) { v,_,stop in
                guard let att = v as? NSTextAttachment else { return }
                if attachmentViewMap[ObjectIdentifier(att)] == nil {
                    allMapped = false
                    stop.pointee = true
                }
                if let table = v as? TableAttachment {
                    currentTableGenSum &+= table.contentGeneration
                }
            }
            if allMapped && currentTableGenSum == lastUAVTableGenSum {
                return
            }
        }
        // [2026-09-14 降噪] 此处原有「先对 textStorage 做一遍全量属性扫描数图片附件、再打一行
        // `[UAV] enter imgAttach=… prevViews=… tcW=…`」（全天 369 行）。两个理由删除：
        //   ① 该扫描结果**只服务于这行日志**（无其他消费者）；
        //   ② 进入本函数这件事本身由 `[RefreshAttachViews]`/`[REFRESH] entry` 与
        //      `[IMG][NEW]/[REUSE]/[MAKEVIEW]` 覆盖，逐次打印只报"调用了几次"。
        // 净效果：既少一行日志，也少一遍 O(属性数) 扫描。
        let previousViewMap = attachmentViewMap
        var newViews: [UIView] = []
        var newViewMap: [ObjectIdentifier: UIView] = [:]
        var reusedIds: Set<ObjectIdentifier> = []

        let textStorage = self.textStorage
        guard let layoutManager = self.layoutManager as? MiniClawLayoutManager else {
            for view in attachmentViews { view.removeFromSuperview() }
            attachmentViews.removeAll()
            attachmentViewMap.removeAll()
            lastUAVStorageLen = -1
            lastUAVWidth = -1
            lastUAVViewCount = -1
            return
        }

        let fullRange = NSRange(location: 0,length: textStorage.length)
        let containerWidth = self.textContainer.size.width

        let savedContainerHeight = self.textContainer.size.height
        if savedContainerHeight<CGFloat.greatestFiniteMagnitude {
            self.textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }
        layoutManager.invalidateGlyphs(forCharacterRange: fullRange,changeInLength: 0,actualCharacterRange: nil)
        layoutManager.ensureLayout(forCharacterRange: fullRange)

        textStorage.enumerateAttribute(.attachment,in: fullRange,options: []) { value,range,_ in
            guard let attachment = value as? NSTextAttachment else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range,actualCharacterRange: nil)
            var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange,in: self.textContainer)
            let existingView = previousViewMap[ObjectIdentifier(attachment)]
            // not yet recalculated (e.g. during rebuildAttachViews after an
            if boundingRect.width<1 || (containerWidth>0 && boundingRect.width>containerWidth) {
                boundingRect.size.width = containerWidth
            }

            let attachId = ObjectIdentifier(attachment)
            let view: UIView

            if let existingView = previousViewMap[attachId] {
                var stale = false
                if let imageAttach = attachment as? ImageAttachment {
                    if imageAttach.needsViewRebuild {
                        AppLogger.shared.info("[IMG][UAV] STALE-needsRebuild src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF)", category: "ChatList.Attach")
                        stale = true
                        imageAttach.needsViewRebuild = false
                    }
                    // and recurse back into `rebuildAttachViews` during
                    // `refreshAttachViews`. [AttachHang defensive guard]
                    if imageAttach.loadedImage == nil {
                        imageAttach.onLoad = { [weak self] in
                            DispatchQueue.main.async { self?.rebuildAttachViews() }
                        }
                        imageAttach.beginLoadingIfNeeded()
                    } else {
                        imageAttach.onLoad = nil
                    }
                    if !stale && imageAttach.loadedImage != nil {
                        let hasImageView = existingView.subviews.contains(where: { $0 is UIImageView || ($0.subviews.contains(where: { $0 is UIImageView })) })
                        if !hasImageView {
                            AppLogger.shared.info("[IMG][UAV] STALE-placeholderToLoaded src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — replacing placeholder with image view", category: "ChatList.Attach")
                            stale = true
                        }
                    }
                } else if let videoAttach = attachment as? VideoAttachment {
                    videoAttach.onLoad = { [weak self] in
                        DispatchQueue.main.async { self?.rebuildAttachViews() }
                    }
                    videoAttach.beginLoadingIfNeeded()
                    if videoAttach.thumbnail != nil {
                        stale = !existingView.subviews.contains(where: { $0 is UIImageView || ($0.subviews.contains(where: { $0 is UIImageView })) })
                    }
                } else if let mathAttach = attachment as? MathAttachment {
                    mathAttach.onLoad = { [weak self] in
                        self?.scheduleMathCoalesce()
                    }
                    mathAttach.beginRenderingIfNeeded()
                    if mathAttach.renderedImage != nil {
                        stale = !existingView.subviews.contains(where: { $0 is UIImageView || ($0.subviews.contains(where: { $0 is UIImageView })) })
                    }
                } else if let codeBlock = attachment as? CodeBlockAttachment {
                    codeBlockViewCache[codeBlock.blockIndex] = existingView
                } else if let tableAttach = attachment as? TableAttachment {
                    // MarkdownView fast-path stays alive) but the
                    //
                    // EXCEPT while the
                    let liveScroll = TableAttachment.tableScrollView(in: existingView)
                    let sizeMismatch = abs(existingView.frame.size.height-boundingRect.height)>1
                        || abs(existingView.frame.size.width-boundingRect.width)>1
                    if let liveScroll,
                       liveScroll.isTracking || liveScroll.isDragging || liveScroll.isDecelerating {
                        if tableAttach.needsViewRebuild || sizeMismatch {
                            liveScroll.onInteractionEnded = { [weak self] in
                                DispatchQueue.main.async { self?.rebuildAttachViews() }
                            }
                        }
                    } else if tableAttach.needsViewRebuild {
                        stale = true
                        tableAttach.needsViewRebuild = false
                    } else if sizeMismatch {
                        stale = true
                    }
                }

                if stale {
                    existingView.removeFromSuperview()
                    if let imageAttach = attachment as? ImageAttachment {
                        AppLogger.shared.info("[IMG][UAV] RECREATE src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — same attachment, but stale view → makeView", category: "ChatList.Attach")
                        view = imageAttach.makeView(width: boundingRect.width)
                    } else if let videoAttach = attachment as? VideoAttachment {
                        view = videoAttach.makeView(width: boundingRect.width)
                    } else if let mathAttach = attachment as? MathAttachment {
                        view = mathAttach.makeView(width: boundingRect.width)
                    } else if let tableAttach = attachment as? TableAttachment {
                        if let oldScroll = TableAttachment.tableScrollView(in: existingView),
                           oldScroll.contentOffset.x>0 {
                            tableAttach.preservedScrollOffset = oldScroll.contentOffset
                        }
                        tableAttach.onOpenURL = { [weak self] url in
                            if let coordinator = self?.delegate as? MarkdownView.Coordinator,
                               let openURL = coordinator.openURL {
                                openURL(url)
                            } else {
                                UIApplication.shared.open(url)
                            }
                        }
                        view = tableAttach.makeView(width: boundingRect.width)
                    } else {
                        view = existingView
                    }
                } else {
                    if let imageAttach = attachment as? ImageAttachment {
                        AppLogger.shared.info("[IMG][UAV] REUSE src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — view kept, only frame updated", category: "ChatList.Attach")
                    }
                    view = existingView
                }
                reusedIds.insert(attachId)
                // [抖动诊断 2026-09-12] 附件（尤其图片）视图 frame 发生**实际位移**时打一条。
                // 高度稳定但图片位置在跳 = 视觉上的「抖」，此前只查了高度与 offset，
                // 遗漏了「附件视图重定位」这条路径（本会话特征 = 消息含一张大图）。
                let newFrame = CGRect(origin: boundingRect.origin,size: view.frame.size)
                if view.frame != newFrame, attachment is ImageAttachment {
                    let cv = findCollectionView()
                    AppLogger.shared.info(
                        "[Jitter] IMG-FRAME y \(String(format: "%.1f", view.frame.origin.y))→\(String(format: "%.1f", newFrame.origin.y)) h=\(String(format: "%.1f", view.frame.height)) x=\(String(format: "%.1f", newFrame.origin.x)) tcW=\(String(format: "%.1f", self.textContainer.size.width)) boundsH=\(String(format: "%.1f", self.bounds.height)) scroll=\((cv?.isDragging ?? false) ? "drag" : ((cv?.isDecelerating ?? false) ? "decel" : "idle"))",
                        category: "Jitter")
                }
                view.frame = newFrame
            } else if let codeBlock = attachment as? CodeBlockAttachment {
                // Try to reuse the previous view at the same index via updateExistingAttachView.
                if let previousView = codeBlockViewCache[codeBlock.blockIndex] {
                    codeBlock.updateExistingAttachView(previousView)
                    view = previousView
                    // Trust the height computed by updateExistingAttachView from the
                    view.frame = CGRect(
                        origin: boundingRect.origin,
                        size: CGSize(width: boundingRect.width,height: view.frame.size.height)
                    )
                } else {
                    view = codeBlock.makeView(width: boundingRect.width)
                }
                codeBlockViewCache[codeBlock.blockIndex] = view
            } else if let table = attachment as? TableAttachment {
                // case taps fell through to UIApplication.open and miniclaw://
                table.onOpenURL = { [weak self] url in
                    if let coordinator = self?.delegate as? MarkdownView.Coordinator,
                       let openURL = coordinator.openURL {
                        openURL(url)
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
                view = table.makeView(width: boundingRect.width)
            } else if let thematicBreak = attachment as? ThematicBreakAttachment {
                view = thematicBreak.makeView(width: boundingRect.width)
            } else if let imageAttach = attachment as? ImageAttachment {
                AppLogger.shared.info("[IMG][UAV] NEW src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — no previous view (first render OR ObjectIdentifier changed) → makeView", category: "ChatList.Attach")
                // into rebuildAttachViews. [AttachHang defensive guard]
                if imageAttach.loadedImage == nil {
                    imageAttach.onLoad = { [weak self] in
                        DispatchQueue.main.async { self?.rebuildAttachViews() }
                    }
                    imageAttach.beginLoadingIfNeeded()
                } else {
                    imageAttach.onLoad = nil
                }
                view = imageAttach.makeView(width: boundingRect.width)
            } else if let videoAttach = attachment as? VideoAttachment {
                videoAttach.onLoad = { [weak self] in
                    DispatchQueue.main.async { self?.rebuildAttachViews() }
                }
                videoAttach.beginLoadingIfNeeded()
                view = videoAttach.makeView(width: boundingRect.width)
            } else if let audioAttach = attachment as? AudioAttachment {
                view = audioAttach.makeView(width: boundingRect.width)
            } else if let fileAttach = attachment as? FileAttachment {
                view = fileAttach.makeView(width: boundingRect.width)
            } else if let mathAttach = attachment as? MathAttachment {
                mathAttach.onLoad = { [weak self] in
                    self?.scheduleMathCoalesce()
                }
                mathAttach.beginRenderingIfNeeded()
                view = mathAttach.makeView(width: boundingRect.width)
            } else {
                return
            }

            if boundingRect.origin == .zero {
                layoutManager.invalidateGlyphs(forCharacterRange: range,changeInLength: 0,actualCharacterRange: nil)
                layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0,length: textStorage.length))
                let retry = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range,actualCharacterRange: nil),in: self.textContainer)
                if retry.origin != .zero {
                    boundingRect = retry
                }
            }
            view.frame.origin = boundingRect.origin
            if view.superview !== self {
                self.addSubview(view)
            }
            newViews.append(view)
            newViewMap[attachId] = view
        }

        let newViewSet = Set(newViewMap.values.map { ObjectIdentifier($0) })
        for (id,view) in previousViewMap where !reusedIds.contains(id) && newViewMap[id] == nil {
            if newViewSet.contains(ObjectIdentifier(view)) { continue }
            view.removeFromSuperview()
        }

        if self.textContainer.size.height != savedContainerHeight {
            self.textContainer.size.height = savedContainerHeight
        }

        attachmentViews = newViews
        attachmentViewMap = newViewMap
        let uavStorage = self.textStorage
        lastUAVStorageLen = uavStorage.length
        var sum: UInt64 = 0
        uavStorage.enumerateAttribute(.attachment,in: NSRange(location: 0,length: uavStorage.length),options: []) { v,_,_ in
            if let table = v as? TableAttachment { sum &+= table.contentGeneration }
        }
        lastUAVTableGenSum = sum
        lastUAVWidth = self.textContainer.size.width
        lastUAVViewCount = newViewMap.count
        setNeedsDisplay()
    }

    private func rebuildAttachViews() {
        AppLogger.shared.info("[REFRESH] entry — async media-load callback fired (image/video/math finished loading); will run refreshAttachViews + invalidateCellSize", category: "ChatList.Attach")
        guard window != nil else {
            pendingRefreshAfterWindowAttach = true
            return
        }
        // Re-entry guard: `invalidateCellSizeIfChanged` below triggers
        // re-enter `layoutSubviews` → `rebuildAttachViews` if the cell's
        if isRefreshingAttachments {
            reentryGuardHits &+= 1
            attachLogger.warning("[AttachHang][Refresh] RE-ENTRY BLOCKED hits=\(self.reentryGuardHits) window=\(self.window != nil) attachmentViews=\(self.attachmentViews.count)")
            return
        }
        isRefreshingAttachments = true
        defer { isRefreshingAttachments = false }
        //
        if let layoutManager = self.layoutManager as? MiniClawLayoutManager {
            layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0,length: self.textStorage.length),actualCharacterRange: nil)
        }
        // (b) reset the sizeThatFits fingerprint so invalidateCellSizeIfChanged
        lastSizedStorageFingerprint = 0
        lastSizedWidth = -1
        lastComputedHeight = 0
        // otherwise refreshAttachViews sees an empty previousViewMap
        for view in attachmentViews { view.removeFromSuperview() }
        attachmentViews.removeAll()
        attachmentViewMap.removeAll()
        codeBlockViewCache.removeAll()
        // Reset dedupe fingerprint so the next refreshAttachViews fully runs.
        lastUAVStorageLen = -1
        lastUAVWidth = -1
        lastUAVViewCount = -1
        refreshAttachViews()
        // go through invalidateCellSizeIfChanged() which clears the
        invalidateCellSizeIfChanged()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            layer.contents = nil
            for sub in attachmentViews {
                sub.layer.contents = nil
            }
        } else {
            if pendingRefreshAfterWindowAttach {
                pendingRefreshAfterWindowAttach = false
                DispatchQueue.main.async { [weak self] in
                    self?.rebuildAttachViews()
                }
            }
        }
    }

    override func layoutSubviews() {
        let layoutStart = CACurrentMediaTime()
        defer {
            let elapsed = (CACurrentMediaTime()-layoutStart)*1000
            if elapsed >= 50 {
                let attrLen = self.textStorage.length
                let head = attrLen>0
                    ? (self.textStorage.string as NSString)
                        .substring(to: min(40,attrLen))
                        .replacingOccurrences(of: "\n", with: "⏎")
                    : ""
                let ptr = String(format: "%p", Int(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
                LoggingManager.shared.writeRawLine(
                    category: "MarkdownLayout",
                    level: "WARN",
                    message: "[HangFix][LayoutSubviews] 💀 \(String(format: "%.0f", elapsed))ms tv=\(ptr) attrLen=\(attrLen) bounds=\(String(format: "%.0fx%.0f", self.bounds.width, self.bounds.height)) head=\"\(head)\""
                )
                LoggingManager.shared.flush()
            }
        }
        super.layoutSubviews()

        //
        // MiniClaw-2026-05-13-084827.ips: every layout pass re-triggers a full
        if textContainer.size.height<CGFloat.greatestFiniteMagnitude {
            textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }

        let currentWidth = textContainer.size.width

        // `MarkdownView.sizeThatFits` — so sub-pt float jitter from
        // cell self-sizing doesn't repeatedly kick `rebuildAttachViews`.
        let widthDelta = abs(currentWidth-lastLayoutWidth)
        if currentWidth>0 && widthDelta>0.5 {
            lastLayoutWidth = currentWidth
            // Also reset the invalidateCellSizeIfChanged fingerprint so it
            if let coord = (self.delegate as? MarkdownView.Coordinator) {
                coord.cachedSizes.removeAll(keepingCapacity: true)
            }
            lastSizedStorageFingerprint = 0
            lastSizedWidth = -1
            let storage = self.textStorage
        if storage.length>0 {
                var ranges: [NSRange] = []
                storage.enumerateAttribute(.attachment,in: NSRange(location: 0,length: storage.length),options: []) { value,range,_ in
                    if let table = value as? TableAttachment {
                        table.invalidateCachedLayoutForWidthChange()
                        ranges.append(range)
                    }
                }
                if !ranges.isEmpty,let lm = self.layoutManager as? MiniClawLayoutManager {
                    for r in ranges {
                        lm.invalidateLayout(forCharacterRange: r,actualCharacterRange: nil)
                    }
                }
            }
            if !attachmentViews.isEmpty {
                rebuildAttachViews()
            } else if hasUnrenderedAttachments {
                // but refreshAttachViews was skipped earlier because width was 0.
                refreshAttachViews()
                invalidateIntrinsicContentSize()
                invalidateCellSizeIfChanged()
            } else {
                invalidateIntrinsicContentSize()
                invalidateCellSizeIfChanged()
            }
            return
        }

        // match the freshly computed glyph bounding rects. This corrects the
        // first-load case where refreshAttachViews() runs before sizeThatFits
        guard !attachmentViews.isEmpty,
              let layoutManager = self.layoutManager as? MiniClawLayoutManager else { return }
        let textStorage = self.textStorage
        let fullRange = NSRange(location: 0,length: textStorage.length)

        textStorage.enumerateAttribute(.attachment,in: fullRange,options: []) { value,range,_ in
            guard let attachment = value as? NSTextAttachment else { return }
            let attachId = ObjectIdentifier(attachment)
            guard let view = attachmentViewMap[attachId] else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range,actualCharacterRange: nil)
            var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange,in: self.textContainer)
            // retry from refreshAttachViews. If TextKit returns
            if boundingRect.origin == .zero {
                layoutManager.invalidateGlyphs(forCharacterRange: range,changeInLength: 0,actualCharacterRange: nil)
                layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0,length: textStorage.length))
                let retry = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range,actualCharacterRange: nil),in: self.textContainer)
                if retry.origin != .zero {
                    boundingRect = retry
                }
            }
            if boundingRect.origin != .zero || view.frame.origin == .zero {
                if view.frame.origin != boundingRect.origin {
                    view.frame.origin = boundingRect.origin
                }
            }
        }
    }

    /// [2026-09-14 探针落盘修复] `AppLogger` 的攒批缓冲是**逐实例**的（`pendingLock` 是实例属性，
    /// 且 flush 只在**该实例的下一次 log 调用**时判定：`count >= 32 || sinceFlush >= 1s`）。
    /// 本属性原为 `private let … = AppLogger(category:)` ⇒ **每个 MarkdownTextView 各持一个缓冲**：
    /// 单个流式块在几分钟内只写十几行，既凑不满 32 条、又没有后续调用来触发时间判定
    /// ⇒ **整批滞留在内存、永不落盘**（真机实证 19:04–19:06：`engineTextHeight=471.3` 已证明
    /// 本文件的测量/上报路径确实执行了，但 `[CellSize]` 一行都没有；而同一时刻
    /// `[PLAF]`/`[ChatList.*]` 那 264 行全在 —— 因为 `sizingLogger` 是 **static** 的）。
    /// ⇒ 这不是"路径没跑"，是探针被吞。改为**全类共享同一实例**（调用量合并，足够触发 1s 判定）。
    private static let sharedCellSizeLogger = AppLogger(category: "CellSize")
    private let cellSizeLogger = MarkdownTextView.sharedCellSizeLogger

    /// currently in `textStorage`. Used as part of the cell-size dedup
    /// fingerprint so in-place table mutations defeat the early-exit even
    /// when textStorage.length is constant.
    private func currentTableGenerationSum() -> UInt64 {
        let storage = textStorage
        guard storage.length>0 else { return 0 }
        var sum: UInt64 = 0
        storage.enumerateAttribute(.attachment,in: NSRange(location: 0,length: storage.length),options: []) { value,_,_ in
            if let table = value as? TableAttachment {
                sum &+= table.contentGeneration
            }
        }
        return sum
    }

    /// [2026-11-25 文末空白修复] 流式期禁止用 usedRect 校正测量值：
    /// 流式只允许长高，若在追加过程中按"当前排版高度"回削，会与"只长不缩"闸门打架。
    /// 由 `MarkdownView.updateUIView` 按 `isStreaming` 写入。
    var suppressUsedRectTrim = false

    /// 找到承载本视图的 cell 在 collectionView 里的 item 下标（没有则 nil）。
    private func enumerateOwningCellIndex() -> Int? {
        guard let cv = findCollectionView() else { return nil }
        var v: UIView? = self
        while let cur = v {
            if let cell = cur as? UICollectionViewCell, let ip = cv.indexPath(for: cell) {
                return ip.item
            }
            v = cur.superview
        }
        return nil
    }

    func invalidateCellSizeIfChanged() {
        guard textContainer.size.width>1 else {
            return
        }
        // [2026-09-08 交汇处卡顿修复] **defer 检查前置——先拒后测改为先拒不测**。
        // 真机日志（MiniClaw-2026-09-08 3.log）：滑动期 deferSelfSizing 激活时，
        // 本函数对每个复用 cell **先真跑一次 sizeThatFits（含附件块 = mtv 全量
        // 重排 755-811ms）**，测完才发现 defer 拒绝消费 → 「SKIPPED … will retry」
        // 风暴（delta 高达 ±2500pt）+ 0.6s 重试循环贯穿整个滑动 → 回滑到新旧
        // 消息交汇处（cell 密集复用区）定点卡一下。
        // 修复：无 ImageAttachment 例外时，defer 激活期**直接 arm 一次性重试并
        // 返回（零测量成本）**；滚动结束后 deferSelfSizing=false，
        // preferredLayoutAttributesFitting 的 flush 自然消费真实高度。
        // （ImageAttachment 的 placeholder→loaded 大增长例外保留：仍先测量，
        //   largeGrowth 放行——见函数后段原 defer 块。）
        // [Fix 2026-09-14 「拖动期内容增长不更新高度」治本]
        // ⚠️ 原实现在**此处**（函数入口）整段拦截：`deferSelfSizing == true` 时"零测量直接 return"。
        // 它的初衷是省成本（滑动期每 cell 跑 sizeThatFits 含附件块 755-811ms，见下方大段注释），
        // 但它把「**内容变长**」这个**事实**也一起否定了 ⇒ cell 高停在旧值、内容溢出 cell
        // ⇒ 与相邻 cell（工具指示器）重叠。
        // 真机实证（17:47）：`cellH` 连续 10 帧恒定 329.3，而 `tvContentH` 从 1067.3 涨到 1342.0
        //（差 **1012pt**）；37 条欠高全部命中，其中 **34 条 `scroll=drag`**；且松手后（`streaming=0`）
        // `cellH` 仍是 329.3 ⇒ 解冻后也没有补测。
        // ⇒ 判定**下移到结果处**（见 `delta` 之后）：变矮仍拒绝（防抖，原意保留），变高则采纳。
        // 成本护栏天然存在：紧随其后的"内容指纹未变 ⇒ return"早退会让**未变化的块零成本**，
        // 真正会测的只有"内容真的变了"的块（流式期就是那一个流式块）。
        // `sizeThatFits` → `invalidateCellSizeIfChanged`. Without this guard
        if isInvalidatingCellSize {
            reentryGuardHits &+= 1
            cellSizeLogger.warning("[AttachHang][CellMetrics] RE-ENTRY BLOCKED hits=\(self.reentryGuardHits) tcW=\(String(format: "%.0f", self.textContainer.size.width)) lastH=\(String(format: "%.1f", self.lastComputedHeight))")
            return
        }
        // [2026-11-15 拖动掉帧] 手势冻结期**不测量**：测量是 O(文本长度) 的 TextKit 全排，
        // 拖动期反复量一次就是几百 ms/秒（真机 stfMs 峰值 467ms）。
        // 只置一个标记，settle 解冻后统一 reconfigure 补测（见 `pendingPostFreezeRemeasure`）。
        if let listLayout = findCollectionView()?.collectionViewLayout as? MessageListLayout,
           listLayout.deferSelfSizing {
            // [2026-11-25 拖动期流式空白] 冻结的本意是"省 CPU"（拖动期不许全表 TextKit 重排），
            // 但它把**正在流式的这一行**也一起冻了 ⇒ 文字明明在长、行高不动 ⇒ 内容被裁/留白，
            // 松手才一次性补账（用户看到的就是"拖动就卡、就空白"）。
            // 只放行流式行：整段手势里它是最多一个 cell 的测量，成本可控；
            // 其它行继续走原冻结路径（pendingPostFreezeRemeasure + settle 补测）。
            let owningIndex = enumerateOwningCellIndex()
            if owningIndex == nil || !listLayout.isStreamingCell(owningIndex!) {
                Self.pendingPostFreezeRemeasure = true
                return
            }
        }
        let measureWidth: CGFloat = bounds.width>1 ? bounds.width : textContainer.size.width
        let tableGenSum = currentTableGenerationSum()
        // [2026-09-13 指纹统一] 用 `ContentFingerprint`（长度 + 全量哈希）替代纯 `textStorage.length`：
        // 等长改写（长度不变、内容不同）在纯长度判据下会被当"未变"⇒ 返回陈旧高度。
        // 成本可接受：一次 O(N) 字节扫描，命中后省下的是完整 TextKit 重排（远贵于扫描）。
        if lastSizedStorageFingerprint != 0,
           ContentFingerprint.of(textStorage.string) == lastSizedStorageFingerprint,
           abs(measureWidth-lastSizedWidth)<0.5,
           tableGenSum == lastSizedTableGenSum,
           lastComputedHeight>0 {
            return
        }
        // 节流：距上次测量不足 80ms 就先排一个尾随任务，避免每条 chunk 都全量排版。
        // 位置必须在指纹早退**之后**（未变化的块零成本），且在 sizeThatFits **之前**。
        let nowTs = CACurrentMediaTime()
        let minInterval: CFTimeInterval = 0.08
        if nowTs - lastMeasureAt < minInterval {
            scheduleTrailingMeasure(after: minInterval - (nowTs - lastMeasureAt))
            return
        }
        lastMeasureAt = nowTs

        isInvalidatingCellSize = true
        defer { isInvalidatingCellSize = false }
        var newHeight = sizeThatFits(CGSize(width: measureWidth,height: .greatestFiniteMagnitude)).height
        if textContainer.size.height<CGFloat.greatestFiniteMagnitude {
            textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }
        // [2026-11-20 正文尾部空白] `sizeThatFits` 在长文本上会返回比实际排版更高的值
        // （真机：正文写完后又空了约 100pt 才到状态行，tvContentH 与 cellH 却"对得上"）。
        // 判据：字形已全部排完（glyphs == storage.length）、不在流式中、且 usedRect 明显更矮。
        // 只用它**修正测量值**，不改 textView 的 frame（历史事故就是因为在探针里改几何）。
        if textStorage.length > 0, !suppressUsedRectTrim {
            let glyphCount = layoutManager.numberOfGlyphs
            // [2026-11-25 文末空白修复] 原条件 `glyphCount == textStorage.length` 过严：
            // emoji / 组合字符 / 连字都会让两者不等 ⇒ 这个"测量比排版高就回削"的唯一闸门
            // 在真机上**一次都没跑过**（日志 0 次），文末因此多留一行空白。
            // 现在只要求"确实排过版"，并且**只在非流式**时校正（流式期只长不缩）。
            if glyphCount > 0 {
                let usedH = layoutManager.usedRect(for: textContainer).height
                    + textContainerInset.top + textContainerInset.bottom
                if usedH > 1, usedH < newHeight - 4 {
                    cellSizeLogger.info("[CellSize] USED-RECT TRIM contentH=\(String(format: "%.1f", newHeight)) usedH=\(String(format: "%.1f", usedH)) glyphs=\(glyphCount) storage=\(textStorage.length) — 采用排版实际高度")
                    newHeight = usedH
                }
            }
        }

        let previousHeight = lastComputedHeight
        if abs(newHeight-previousHeight) <= 1 {
            lastSizedStorageFingerprint = ContentFingerprint.of(textStorage.string)
            lastSizedWidth = measureWidth
            lastSizedTableGenSum = tableGenSum
            return
        }
        let delta = newHeight-previousHeight

        // [2026-11-20 列表来回跳/正文被截断] 复用 cell 时 `bounds.width` 会短暂等于旧值，
        // 宽度一变就会多/少折一行（真机 831 ↔ 852.3，差一行）。此时若采纳**变矮**，
        // 正文当场被裁；下一帧宽度恢复又变高 ⇒ 列表来回跳。
        // 规则：宽度不一致时只允许"变高"，不允许"变矮"；待宽度稳定后再走正常流程。
        let widthChanged = lastSizedWidth > 1 && abs(measureWidth - lastSizedWidth) > 1
        if delta < 0, widthChanged {
            cellSizeLogger.info("[CellSize] SKIP-SHRINK widthChanged measureW=\(String(format: "%.1f", measureWidth)) lastW=\(String(format: "%.1f", lastSizedWidth)) newH=\(String(format: "%.1f", newHeight)) prevH=\(String(format: "%.1f", previousHeight))")
            scheduleTrailingMeasure(after: 0.1)
            return
        }

        // [Fix 2026-09-14] 冻结期（手势/减速中）**只拒绝收缩、放行增长** —— 这是本子系统的既定原则，
        // 原实现把它做成了"入口整段拦截"，导致"内容变长"也被否定（→ 溢出重叠，见函数上方说明）。
        // 现在只在**结果处**拒绝收缩；变高照常采纳并上报（内容事实必须尊重；
        // 由此产生的"上方 cell 变高"对下方内容的位移，由既有 `pendingAboveShift` 机制补偿 offset）。
        // ⚠️ [2026-09-14 收敛后]**这是本子系统冻结期唯一的门**。上方那段「只拒收缩」的语义、
        // 以及下方 `isDeferred` 分支里所有关于"放行/拒绝"的历史分支，最终都收敛到这一个 if。
        // 改它之前必须先读 `MessageListLayout.shouldInvalidateLayout` 里 `deferSelfSizing` 分支的
        // `liveShrink −160pt` 事故注释：冻结期一旦允许收缩，拖动中会看到 cell 当场缩下去、下方内容上跳。
        // [2026-11-20 拖动期空白] 冻结期"只拒收缩"针对的是**同一段内容**在屏上变矮；
        // 但 cell 复用时内容已经换成另一块（指纹不同），沿用旧的高个子只会留一片空白，
        // 松手重测才消失（真机 16:25 截图：两个思考行之间的大块空白）。
        // 判据：指纹变了 ⇒ 这是"换内容"而不是"内容缩水" ⇒ 允许立即收敛。
        let contentReplaced = lastSizedStorageFingerprint == 0
            || ContentFingerprint.of(textStorage.string) != lastSizedStorageFingerprint
        if (findCollectionView()?.collectionViewLayout as? MessageListLayout)?.deferSelfSizing == true,
           delta < 0,
           !contentReplaced {
            armDeferredRemeasure()
            return
        }

        // [2026-09-12 裁尾修复+诊断] **引擎文本实测上报** + 零歧义欠高探针。
        //
        // 上报量 = `newHeight`（本视图在自身 `bounds.width` 下刚测出的文本高），**单调取大**。
        // **刻意不含 cell 当前高度**：cell 被抬高后 SwiftUI 不会跟着抬高本视图，任何含
        // cell 高的增量都会每轮再叠一次差值 → 高度跑飞（真机 1365→1383→…→1455，
        // 消息中间大块空白）。由 List 层在提交点用「本值 + 固定装饰」作为下限。
        //
        // 探针判据 `cell.bounds.height < newHeight`：cell 比屏上文本实测更矮 ⇒ 必然裁内容。
        // 不依赖任何装饰差推算（原 `FIRST-MEASURE CORRECTION` 用 `>8` 阈值，会漏掉 4pt 级裁字）。
        if let cell = findCell() as? SelfSizingCell, newHeight > 1 {
            // **最新实测覆盖，不取单调最大**：流式期间渲染会带「表格尾拆分 + 纯文本后缀」，
            // 布局比流式结束后的**最终渲染更高**；若取 max，该历史高值会作为下限残留
            // → 流式结束后 cell 下方出现空白（真机 IMG_4703 之后的新症状，重进会话清零即恢复）。
            // 旧值的「串内容」风险由 `engineTextContentKey` 判定兜住（见其声明处说明）。
            cell.engineTextHeight = newHeight
            cell.engineTextContentKey = cell.contentKey
            cell.engineTextValid = true
            if cell.bounds.height > 4, cell.bounds.height < newHeight - 0.5 {
                cellSizeLogger.info("[CellSize] UNDER-HEIGHT cellH=\(String(format: "%.1f", cell.bounds.height)) textNeed=\(String(format: "%.1f", newHeight)) delta=\(String(format: "%.1f", newHeight-cell.bounds.height)) viewH=\(String(format: "%.1f", bounds.height)) measureW=\(String(format: "%.1f", measureWidth)) tcW=\(String(format: "%.1f", textContainer.size.width)) storage=\(textStorage.length) prevH=\(String(format: "%.1f", previousHeight)) — cell 比文本所需更矮，内容必然被裁")
            }
        }

        // Height genuinely moved. Decide the
        let cvOpt = findCollectionView()
        let layout = cvOpt?.collectionViewLayout as? MessageListLayout
        let isDeferred = layout?.deferSelfSizing ?? false

        //
        // correct 280pt by refreshAttachViews — is clipped by the cell's
        if isDeferred {
            // [Fix 2026-09-14 「拖动期高度链整体冻死」治本 · 决策：放行增长]
            //
            // 四路门控审计（W1/W2/W3/W4）+ 业界调研收敛到这一处，真机实证：
            // `[invalidateCell] SKIPPED … delta=+NN` **139 条，正 delta 139 / 负 delta 0** ⇒ 增长被 100% 拒绝。
            // 而这里 return 掉的正是本链**唯一**能刷新几何的两个动作：
            //   · `cell.clearCachedHeight()`（下方）⇒ 不清 ⇒ `lastCalcH` 永不过期
            //     ⇒ PLAF 的宽度 dedup（`MessageListInfrastructure:630`，无内容维度、无流式豁免）每帧命中 ⇒ 返回旧高
            //   · `collectionViewLayout.invalidateLayout()`（下方）⇒ 不重排 ⇒ `invalidationContext`
            //     不跑 ⇒ 条目 `.measured` 永不重写
            // ⇒ 内容恒**最新代**（`BridgedCellViews:16-18` 的 `@ObservedObject block` 直喂 cell，
            //   绕过 `applySnapshot`/`streamingUIUpdatesSuspended`）而高度恒**旧代**
            // ⇒ 真机病形：拖动期「cell 帧 126 / 布局条目 1461」正文被裁在 126 内；
            //   settle 一跳后 126 以 `.measured` 写回为权威 ⇒ 其后所有 cell 的 y 上移 1335pt ⇒ **与工具指示器重叠**。
            //
            // **为什么放行增长是安全的**（此前我一度回退，是被一条**引错的代码引用**误导）：
            // 真正的几何补偿门在 `MessageListLayout:509-537`，其中 **`above` 分支已无手势门**
            //（注释原文「与手势无关，必须做」），**只有 `inside` 分支保留**；而 `inside` 的 `+delta`
            // 正是造成「内容往上顶、盖住上方工具指示器」的那处，**今天已按真机现象删除**。
            // ⇒ 内容与高度同代时，"长高"不改变该 cell 的 **y**，只是 height 变大 ⇒
            //   用户看到的是**自然的向下展开**（顶边固定）；既不需要、也不应该再做 `inside` 补偿。
            // ⇒ 语义修正：**冻结期只拒绝收缩（防抖动），放行增长（内容事实必须尊重）**。
            //
            // [2026-09-14 收敛为单点] 原先此处还有一个
            //   `if (cellHasImageAttachment && isLargeGrowth) || delta > 0 { ALLOW 日志 }
            //    else { SKIPPED 日志 + 内联 0.6s arm + return }`，**已整体删除**。
            // 理由（可复核）：走到这里 `delta > 1` 恒成立 ——
            //   · `|delta| <= 1` 已在上面 return；
            //   · 所有 `delta < 0` 已被上方 `deferSelfSizing == true && delta < 0` 分支提前 return；
            //   · 两个读点（上方判据与下方 `isDeferred`）取的是同一个 `findCollectionView()` 结果、
            //     同为主线程同步执行、且 `isInvalidatingCellSize` 禁止重入 ⇒ 两处 `deferSelfSizing` 必然同值。
            // ⇒ 该 if 恒真、`else` 是死代码（放行增长后的真机日志里 `SKIPPED` 为 0 亦印证）。
            // ⇒「冻结期只拒绝收缩」自此收敛到**唯一一处**（上方 `delta < 0` 的那个 if）；
            //   那一处是本子系统冻结期唯一的门，改动它之前先读 `MessageListLayout` 的 `liveShrink` 事故注释。
            // 同时删除的还有：`cellHasImageAttachment`（每次增长对 textStorage 做一遍全量属性扫描）、
            // `isLargeGrowth`（已无消费者）。旧措辞「image attachment placeholder→loaded 大增长」也已失真 ——
            // 真机 15 条 ALLOW 里有 2 条 `delta = +23.7 / +27.7`（≤30，够不上 `isLargeGrowth`）却带着这行字，
            // 它们是**纯文本增长**。日志串前缀 `ALLOW through defer` 保留，供历史 grep 续接。
            // `warning` ⇒ 立即落盘。此行的攒批滞留曾导致"整场测试零条记录"（见 `sharedCellSizeLogger` 说明）。
            cellSizeLogger.warning("[AttachHang][CellMetrics] ALLOW through defer — growth consumed prev=\(String(format: "%.1f", previousHeight))→new=\(String(format: "%.1f", newHeight)) delta=\(String(format: "%+.1f", delta))")
        }

        lastSizedStorageFingerprint = ContentFingerprint.of(textStorage.string)
        lastSizedWidth = measureWidth
        lastSizedTableGenSum = tableGenSum
        lastComputedHeight = newHeight
        if let coord = self.delegate as? MarkdownView.Coordinator {
            // [高度投毒修复 2026-09-10] 显示侧处于「落后快照」态（250ms 节流复用、
            // storage 短于当前 markdown）时，这里测出的矮高度**不能**配上
            // rawMarkdown 完整长度当指纹写入 cachedSizes——否则 sizeThatFits 的
            // sizeThatFits 的代际守卫（`bindingFingerprint == cachedSizeFingerprint`）会
            // 次次命中矮高度，尾部行被裁。脏态期跳过写入，追赶渲染落地后自然重测。
   // [P5e] 条件已删（stale 状态不再存在），下一步拆掉该包装
            // REPLACE the whole bucket dict
            let widthKey = Int(measureWidth.rounded())
            coord.cachedSizes.removeAll(keepingCapacity: true)
            coord.cachedSizes[widthKey] = newHeight
            // Key the cache generation by the
            // [2026-09-13 指纹统一] 代际键改用内容指纹（原为 `bindingLenForKey` 长度）：
            // 长度不辨等长改写。来源口径与 `MarkdownView.sizeThatFits` 侧一致 ——
            // 有 `rawMarkdown` 就用它，否则用当前 storage 的实际内容。
            coord.cachedSizeFingerprint = ContentFingerprint.of(
                rawMarkdown.isEmpty ? textStorage.string : rawMarkdown)
        
        }

        if previousHeight <= 0 {
            let probeCell = findCell() as? SelfSizingCell
            guard let cell = probeCell,
                  cell.bounds.height>4,
                  abs(cell.bounds.height-newHeight)>8 else {
                // [2026-09-14 观测补盲] 这条早退**跳过几何刷新**（不清 `lastCalcH`、不 `invalidateLayout`），
                // 语义自洽（首测且 cell 现值与实测差 ≤8pt ⇒ 没有需要改的东西）；但它此前**完全静默** ——
                // 于是"函数被调了却没做事"与"函数根本没被调"在日志里长得一模一样。
                // 补一条计数日志让它在真机上可数，重点看：**流式增长期是否也会走到这里**。
                // （`cell` 在 guard 的 else 里不在作用域，故上面用 `probeCell` 兜住取值。）
                firstMeasureSkipCount &+= 1
                // `warning` ⇒ 立即落盘，免疫攒批滞留（见 `sharedCellSizeLogger` 处说明）。
                #if DEBUG
                // [降噪 2026-09-17] 热路径探针统一由 ScrollMetricsRecorder 哨兵开关控制（默认关、2h 过期、内容写 off 可手动关）；实测单日约 1300 行
                // ⚠️ 必须同样用 `#if DEBUG` 包住：`ScrollMetricsRecorder` 自身声明在 `#if DEBUG` 里。
                if ScrollMetricsRecorder.shared.isEnabled {
                    cellSizeLogger.warning("[CellSize] FIRST-MEASURE SKIP #\(firstMeasureSkipCount) cellH=\(String(format: "%.1f", probeCell?.bounds.height ?? -1)) newH=\(String(format: "%.1f", newHeight)) measureW=\(String(format: "%.1f", measureWidth)) storage=\(textStorage.length) isDeferred=\(isDeferred ? 1 : 0) scroll=\(scrollPhaseTagForProbe()) — 首测且就近，本函数在此 return，不改几何")
                }
                #endif
                return
            }
            // [2026-09-12 说明] 此处曾临时加过「写回 memo + 统一缓存」以求收敛。真凶
            //（后台预热用异源 NSLayoutManager 栈把同源高度覆盖成矮值）修复后已回退：
            // 写回值需要 `cell 高 − 文本视图高` 作装饰差，而该差值在「cell 与文本视图
            // 处于不同内容代际」（复用中 / idx=-1）时会失真，实测把 1217pt 抬到 2354.3pt
            // → 消息中间出现大块空白。**兜底不得依赖瞬时不一致的两个量之差。**
            cellSizeLogger.info("[invalidateCell] FIRST-MEASURE CORRECTION cellH=\(String(format: "%.1f", cell.bounds.height)) newH=\(String(format: "%.1f", newHeight)) cellW=\(String(format: "%.1f", cell.bounds.width)) measureW=\(String(format: "%.1f", measureWidth)) tcW=\(String(format: "%.1f", textContainer.size.width)) storage=\(textStorage.length) — cell committed a conflicting height, invalidating")
        }

        if let cell = findCell() as? SelfSizingCell {
            cell.clearCachedHeight()
        }

        cvOpt?.collectionViewLayout.invalidateLayout()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        drawQuoteBars(in: rect)
    }

    func drawQuoteBars(in rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),
              let layoutManager = self.layoutManager as? MiniClawLayoutManager else { return }
        let textStorage = self.textStorage

        let theme = MarkdownTheme()
        let fullRange = NSRange(location: 0,length: textStorage.length)

        struct BarSpan {
            let depth: Int
            var rect: CGRect
        }
        var spans: [BarSpan] = []

        //
        func addBarSpan(depth: Int,range: NSRange) {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range,actualCharacterRange: nil)
            guard glyphRange.length>0 else { return }

            var spanRect: CGRect = .null
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _,usedRect,_,_,_ in
                spanRect = spanRect.isNull ? usedRect : spanRect.union(usedRect)
            }
            guard !spanRect.isNull,spanRect.height>0 else { return }

            if let last = spans.last,last.depth == depth,
               spanRect.minY <= last.rect.maxY+2 {
                spans[spans.count-1].rect = last.rect.union(spanRect)
            } else {
                spans.append(BarSpan(depth: depth,rect: spanRect))
            }
        }

        textStorage.enumerateAttribute(.blockquoteDepth,in: fullRange,options: []) { value,range,_ in
            guard let depth = value as? Int,depth>0 else { return }

            // Split the range into sub-ranges that exclude attachment characters
            var subStart = range.location
            let rangeEnd = range.location+range.length
            for i in range.location..<rangeEnd {
                if textStorage.attribute(.attachment,at: i,effectiveRange: nil) != nil {
                    if i>subStart {
                        addBarSpan(depth: depth,range: NSRange(location: subStart,length: i-subStart))
                    }
                    subStart = i+1
                }
            }
            if subStart<rangeEnd {
                addBarSpan(depth: depth,range: NSRange(location: subStart,length: rangeEnd-subStart))
            }
        }

        // Collect attachment view frames to exclude from bar drawing.
        // TextKit bounding rects for characters near attachments can span the
        // attachment's visual area, causing bars to overlap tables/images.
        let excludeRects = attachmentViews.map { $0.frame }

        // Draw one bar per merged span, splitting around attachment views
        for span in spans {
            // Build list of bar segments by subtracting attachment view regions
            var segments: [(minY: CGFloat,maxY: CGFloat)] = [(span.rect.minY,span.rect.maxY)]
            for exRect in excludeRects {
                // Only exclude if the attachment overlaps this bar's vertical range
                guard exRect.minY<span.rect.maxY && exRect.maxY>span.rect.minY else { continue }
                var newSegments: [(minY: CGFloat,maxY: CGFloat)] = []
                for seg in segments {
                    if exRect.minY <= seg.minY && exRect.maxY >= seg.maxY {
                        // Attachment fully covers this segment — remove it
                        continue
                    } else if exRect.minY>seg.minY && exRect.maxY<seg.maxY {
                        // Attachment splits segment into two
                        newSegments.append((seg.minY,exRect.minY))
                        newSegments.append((exRect.maxY,seg.maxY))
                    } else if exRect.minY <= seg.minY && exRect.maxY>seg.minY {
                        // Attachment trims top of segment
                        newSegments.append((exRect.maxY,seg.maxY))
                    } else if exRect.minY<seg.maxY && exRect.maxY >= seg.maxY {
                        // Attachment trims bottom of segment
                        newSegments.append((seg.minY,exRect.minY))
                    } else {
                        newSegments.append(seg)
                    }
                }
                segments = newSegments
            }

            for seg in segments {
                let segHeight = seg.maxY-seg.minY
                guard segHeight>1 else { continue }
                context.saveGState()
                context.setFillColor(theme.blockquoteBarColor.cgColor)
                for d in 1...span.depth {
                    let x = CGFloat(d-1)*13+1
                    let barRect = CGRect(x: x,y: seg.minY,width: 3,height: segHeight)
                    let barPath = UIBezierPath(roundedRect: barRect,cornerRadius: 2)
                    context.addPath(barPath.cgPath)
                }
                context.fillPath()
                context.restoreGState()
            }
        }
    }
}

// MARK: - MiniClawLayoutManager

let nativeVideoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm"]
final class MiniClawLayoutManager: NSLayoutManager {

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>,count rectCount: Int,forCharacterRange charRange: NSRange,color: UIColor) {
        guard let textStorage = self.textStorage else {
            super.fillBackgroundRectArray(rectArray,count: rectCount,forCharacterRange: charRange,color: color)
            return
        }

        var hasInlineCode = false
        if charRange.location+charRange.length <= textStorage.length {
            textStorage.enumerateAttribute(.inlineCodeBackground,in: charRange,options: []) { value,_,_ in
                if value != nil { hasInlineCode = true }
            }
        }

        guard hasInlineCode,let context = UIGraphicsGetCurrentContext() else {
            super.fillBackgroundRectArray(rectArray,count: rectCount,forCharacterRange: charRange,color: color)
            return
        }

        // Same dynamic color as the theme; resolve
        let bgColor = miniClawInlineCodeBackgroundColor.resolvedColor(with: UITraitCollection.current)
        context.saveGState()
        context.setFillColor(bgColor.cgColor)

        let glyphRange = self.glyphRange(forCharacterRange: charRange,actualCharacterRange: nil)

        var lineFragCount = 0
        enumerateLineFragments(forGlyphRange: glyphRange) { _,_,_,_,_ in
            lineFragCount += 1
        }

        for i in 0..<rectCount {
            var rawRect = rectArray[i]
            guard rawRect.width>2 else { continue }

            var hasVisibleText = false
            var correctedOriginY: CGFloat = rawRect.minY
            var correctedHeight: CGFloat = rawRect.height
            enumerateLineFragments(forGlyphRange: glyphRange) { lineFragRect,usedRect,_,lineGlyphRange,_ in
                guard lineFragRect.midY >= rawRect.minY && lineFragRect.midY <= rawRect.maxY else { return }
                let overlapStart = max(glyphRange.location,lineGlyphRange.location)
                let overlapEnd = min(NSMaxRange(glyphRange),NSMaxRange(lineGlyphRange))
                guard overlapEnd>overlapStart else { return }
                let overlapCharRange = self.characterRange(forGlyphRange: NSRange(location: overlapStart,length: overlapEnd-overlapStart),actualGlyphRange: nil)
                guard overlapCharRange.length>0 else { return }
                let overlapText = (textStorage.string as NSString).substring(with: overlapCharRange)
                if !overlapText.trimmingCharacters(in: .whitespaces).isEmpty {
                    hasVisibleText = true
                    if rawRect.height>usedRect.height+2 {
                        correctedOriginY = usedRect.minY
                        correctedHeight = usedRect.height
                    }
                    if lineFragCount == 1 && rawRect.height<usedRect.height*0.8 {
                        correctedOriginY = usedRect.minY
                        correctedHeight = usedRect.height
                    }
                }
            }
            guard hasVisibleText else { continue }

            rawRect = CGRect(x: rawRect.minX,y: correctedOriginY,width: rawRect.width,height: correctedHeight)

            let codeFont = textStorage.attribute(.font,at: charRange.location,effectiveRange: nil) as? UIFont
            let fontLineHeight = codeFont?.lineHeight ?? rawRect.height
            let bgPaddingV: CGFloat = 2 // top + bottom padding inside the pill
            let bgHeight = min(fontLineHeight+bgPaddingV*2,rawRect.height)
            let bgY = rawRect.midY-bgHeight/2-0.5
            let rect = CGRect(x: rawRect.minX-0.5,y: bgY,width: rawRect.width+1,height: bgHeight)
            let path = UIBezierPath(roundedRect: rect,cornerRadius: 5)
            context.addPath(path.cgPath)
        }
        context.fillPath()
        context.restoreGState()
    }
}

// MARK: - MarkdownTextView

final class AudioTapGesture: UITapGestureRecognizer {
    static var expandTapKey: UInt8 = 0
    var fileURL: URL?

    @objc func handleTap() {
        guard let url = fileURL else { return }
        // 2026-08-12 治本:音频点击走系统预览(Quick Look,与 iOS 文件 App 一致)。
        // 此前是自定义 MiniClawAudioPreviewView——非系统预览形式。
        NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: url)
    }
}

final class VideoTapGesture: UITapGestureRecognizer {
    var fileURL: URL?

    @objc func handleTap() {
        guard let url = fileURL else { return }
        // 2026-08-12 治本:视频点击走系统预览(Quick Look,与 iOS 文件 App 一致)。
        // 此前是自定义 MiniClawVideoFullscreenPlayer——非系统预览形式。
        NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: url)
    }
}
