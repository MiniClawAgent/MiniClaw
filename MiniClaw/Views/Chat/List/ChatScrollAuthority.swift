import UIKit

/// 会话页纵向位置的**唯一写点**：`contentInset` 与 `contentOffset` 的调整只在这里发生。
///
/// 键盘、贴底、流式跟随、贴表都不许自己 `setContentOffset`，只提交一个 `Intent`；
/// offset 由本类按「表 + 视口几何 + inset」算出后**直接写一次**，
/// 不依赖 invalidation context 的 offset 调整（应用时机不确定会留下空白）。
@MainActor
final class ChatScrollAuthority {
    /// 意图：不写坐标，只表达「想保持什么」。
    enum Intent {
        case none
        case pinBottom
        case keepAnchor(rowID: String)
    }

    struct Insets: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }

    private weak var collectionView: UICollectionView?
    private weak var layout: ChatListLayout?
    private var table: RowTable?
    private var insets = Insets(top: 0, bottom: 0)
    /// [S91] 键盘 settle 的代数：只有最新一次 settle 能在下一 runloop 复核 offset。
    private var keyboardSettleGeneration = 0

    init(collectionView: UICollectionView, layout: ChatListLayout) {
        self.collectionView = collectionView
        self.layout = layout
    }

    /// 提交一次变更：表 / inset / 意图可任意组合，只写一次 inset 与一次 offset。
    func commit(table newTable: RowTable? = nil, insets newInsets: Insets? = nil,
                intent: Intent = .none) {
        guard let cv = collectionView, let layout else { return }
        let oldTable = table
        let oldInsets = insets
        let resolvedTable = newTable ?? oldTable
        let requestedInsets = newInsets ?? oldInsets

        // ① top 永远只取安全区：短会话（新建的「你好」这类）也从界面顶部开始排，
        // 不把剩余空间补进 top inset 去把内容顶到输入栏上方。贴底只属于长会话的自然滚动结果。
        // （S23 的 filledTop 贴底方案已撤回：唐唐 2026-12-17 明确反馈新消息应顶部开始。）
        let resolvedInsets = requestedInsets

        if resolvedInsets != oldInsets {
            cv.contentInset = UIEdgeInsets(top: resolvedInsets.top, left: 0,
                                           bottom: resolvedInsets.bottom, right: 0)
            // 滚动指示器与内容同源：否则滚动条到底的位置 ≠ 内容到底的位置，锚点会被误读为漂移。
            cv.scrollIndicatorInsets = cv.contentInset
        }
        if let resolvedTable { layout.install(resolvedTable) }
        table = resolvedTable
        // 夹紧/贴底/锚点一律以**系统实际生效**的 inset 为准，不用我们写进去的期望值。
        // 否则 adjustedContentInset 额外叠加的安全区会造成约 34pt 的锚点漂移。
        insets = Insets(top: cv.adjustedContentInset.top, bottom: cv.adjustedContentInset.bottom)

        // ② 唯一 offset 写入：算好目标后一次到位，不做两段式、不交给别人补。
        let target = adjustment(intent: intent, oldTable: oldTable, newTable: resolvedTable,
                                oldInsets: oldInsets, newInsets: insets, cv: cv)
        let before = cv.contentOffset.y
        let intentLabel = intentName(intent)
        // [S107] 键盘逐帧 follow 时每帧一次 pinBottom commit；每条 AppLogger.info 都要
        // formatLine（两个 DateFormatter）+加锁，60条/0.25s 足够在60Hz里掉帧。
        // 逐帧 pinBottom 不再打日志（几何异常仍有 [Keyboard]/[Chrome]/[Inset] 日志可查）；
        // 表变化/keepAnchor 等语义重要的 commit 仍完整记录。
        if newTable != nil || (intentLabel != "none" && intentLabel != "pinBottom") {
            AppLogger.shared.info(
                "[Scroll] commit intent=\(intentLabel)"
                    + " before=\(String(format: "%.1f", before))"
                    + " target=\(String(format: "%.1f", target))"
                    + " total=\(String(format: "%.0f", resolvedTable?.total ?? 0))"
                    + " bounds=\(String(format: "%.0f", cv.bounds.height))"
                    + " adjBottom=\(String(format: "%.1f", insets.bottom))"
                    + " tableChanged=\(newTable != nil)",
                category: "Scroll")
        }
        let wroteOffset = abs(target - cv.contentOffset.y) > 0.5
        if wroteOffset {
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: target), animated: false)
        }
        // [S106] 只在表变化时 invalidateLayout：S105 的逐帧键盘动画每帧 commit 都
        // invalidateLayout（0.25s 约120次），额外 layout pass 抢帧 → 用户看到一顿一顿。
        // 只改 contentInset/offset 不需要重排 collection layout。
        if newTable != nil { layout.invalidateLayout() }
        // [S157] 新渲染链路诊断：这里上报的是本次 commit 真正做的事（是否写 offset / 表是否变了）。
        RenderHealth.shared.noteScrollCommit(intent: intentTag(intent), before: before,
                                              target: target, wroteOffset: wroteOffset,
                                              tableChanged: newTable != nil)
    }

    private func intentTag(_ intent: Intent) -> String {
        switch intent {
        case .none: return "none"
        case .pinBottom: return "pinBottom"
        case .keepAnchor: return "keepAnchor"
        }
    }

    private func intentName(_ intent: Intent) -> String {
        switch intent {
        case .none: return "none"
        case .pinBottom: return "pinBottom"
        case .keepAnchor(let rowID): return "keepAnchor(\(rowID.suffix(18)))"
        }
    }

    /// [S144] 用户手指正在拖/减速中：流式帧与终态刷新都要先让位，不抢回底部。
    var isUserInteracting: Bool {
        guard let cv = collectionView else { return false }
        return cv.isDragging || cv.isTracking
    }

    /// 只读判定：当前是否贴在底部（贴底时流式跟随，否则保持锚点）。
    var isPinnedToBottom: Bool {
        guard let cv = collectionView, let table else { return true }
        let maxOffset = max(-insets.top, table.total + insets.bottom - cv.bounds.height)
        return maxOffset - cv.contentOffset.y <= 4
    }

    /// [S70] SwiftUI keyboard safe area 让 adjustedContentInset 自己变后，只读回快照，
    /// 不写 offset / 不触发 pin（等 0.3s 的 settle scroll 才动）。
    func syncAutoInsets() {
        guard let cv = collectionView else { return }
        insets = Insets(top: cv.adjustedContentInset.top, bottom: cv.adjustedContentInset.bottom)
    }

    /// 当前 inset / bounds 下的最大可滚 offset（只读；键盘过渡前可先取旧值）。
    var maxOffset: CGFloat {
        guard let cv = collectionView, let table else { return 0 }
        return max(-insets.top, table.total + insets.bottom - cv.bounds.height)
    }

    /// [S124] 当前实际生效的 top inset（只读，搜索定位日志/诊断用）。
    var topInset: CGFloat { insets.top }

    /// [S122] 搜索结果定位：把某一行（命中正文行）滚到视口顶部（顶栏安全区之下）。
    /// 与其他滚动一样，仍是本类唯一写 offset；调用方只给行下标。
    @discardableResult
    func scroll(toRowAt index: Int, additionalOffset: CGFloat = 0, animated: Bool) -> CGFloat? {
        guard let cv = collectionView, let table,
              table.offsets.indices.contains(index) else { return nil }
        // [S126] additionalOffset = 命中行在正文行内部的 y（已含 textVerticalInset）。
        // 让命中词那行出现在导航栏安全区下约 12pt，而不是只把大段正文的第一行滚到顶部。
        let target = min(max(table.offsets[index] + additionalOffset - insets.top, -insets.top), maxOffset)
        if abs(target - cv.contentOffset.y) > 0.5 {
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: target), animated: animated)
        }
        return target
    }

    /// [S70] 键盘动画走完后才调一次：UIScrollView 自带滚到底动画。
    func scrollToBottom(animated: Bool) {
        guard let cv = collectionView else { return }
        if abs(maxOffset - cv.contentOffset.y) > 0.5 {
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: maxOffset), animated: animated)
        }
    }

    /// [S72] 键盘高度变化后：先把 UIKit 自动拨/夹掉的 offset 还原为变化前的位置，
    /// 再立即用 UIScrollView 动画滚到新 inset 的底部（不回退到 0.3s 延迟）。
    func settleKeyboardChange(restoringOffset: CGFloat) {
        guard let cv = collectionView, let table else { return }
        if abs(cv.contentOffset.y - restoringOffset) > 0.5 {
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: restoringOffset), animated: false)
        }
        let maxOffset = max(-insets.top, table.total + insets.bottom - cv.bounds.height)
        if abs(maxOffset - cv.contentOffset.y) > 0.5 {
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: maxOffset), animated: true)
        }
        // [S91] 发送时新用户消息刚把 total 从 2903 拉到 3025，收键盘的几何变化也在同一
        // layout 趟：在 viewDidLayoutSubviews 里发出的那次 animated setContentOffset
        // 只落到了旧底 2583（目标应是 2243）；要等首个流式帧（2.6s 后）才被 pin 修正。
        // 下一 runloop 已经脱离 layout，再按最新 table/insets 复核一次底部目标，必要时补一次滚动。
        // 用 generation 防止连续键盘通知时旧的回调覆盖新的状态。
        keyboardSettleGeneration &+= 1
        let generation = keyboardSettleGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.keyboardSettleGeneration,
                  let cv = self.collectionView else { return }
            let target = self.maxOffset
            let delta = target - cv.contentOffset.y
            AppLogger.shared.info(
                "[Keyboard] settleNext offset=\(String(format: "%.1f", cv.contentOffset.y))"
                    + " target=\(String(format: "%.1f", target))"
                    + " delta=\(String(format: "%.1f", delta))"
                    + " dragging=\(cv.isDragging) tracking=\(cv.isTracking)",
                category: "Keyboard")
            guard abs(delta) > 0.5, !cv.isDragging, !cv.isTracking else { return }
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: target), animated: true)
        }
    }

    // MARK: - [S154] 长按「复制截图」的分页快照（offset 写入仍只在本类）

    /// 把 table 的 [firstRow…lastRow] 行分页绘制为一张长图。
    /// 临时滚动 collectionView 以渲染视口外的行，结束后恢复原 offset；
    /// 调用方一定处于空闲态且 UI 在主线程上。
    func snapshotRows(from firstRow: Int, through lastRow: Int) -> UIImage? {
        guard let cv = collectionView, let table,
              firstRow >= 0, lastRow >= firstRow, lastRow < table.rows.count,
              cv.bounds.width > 1 else { return nil }
        let top = max(0, insets.top)
        let bottom = max(0, insets.bottom)
        let viewport = cv.bounds.height - top - bottom
        guard viewport > 20 else { return nil }
        let startY = table.offsets[firstRow]
        let endY = table.offsets[lastRow] + table.heights[lastRow]
        let totalHeight = endY - startY
        guard totalHeight > 1 else { return nil }

        let savedOffset = cv.contentOffset
        let savedInteraction = cv.isUserInteractionEnabled
        var savedTopEdgeHidden: Bool?
        var savedBottomEdgeHidden: Bool?
        var freezeOverlay: UIView?
        defer {
            // 恢复顺序：先回到用户原来的阅读位置与交互，再撤冻结遮罩（下一主队列拍），
            // 让恢复后的列表已经画出来才露出，避免最后一帧闪回。
            cv.setContentOffset(savedOffset, animated: false)
            cv.isUserInteractionEnabled = savedInteraction
            if #available(iOS 26.0, *),
               let savedTopEdgeHidden, let savedBottomEdgeHidden {
                cv.topEdgeEffect.isHidden = savedTopEdgeHidden
                cv.bottomEdgeEffect.isHidden = savedBottomEdgeHidden
            }
            cv.layoutIfNeeded()
            if let freezeOverlay {
                DispatchQueue.main.async { freezeOverlay.removeFromSuperview() }
            }
        }
        cv.isUserInteractionEnabled = false

        // 清掉可能仍驻留的文字选区，避免把选中高亮带进截图。
        func clearSelection(in view: UIView) {
            if let tv = view as? UITextView {
                tv.selectedTextRange = nil
                // 选区宿主可能还是 first responder；退场一期收起系统编辑菜单（否则玻璃菜单
                // 会作为固定屏幕元素糊进每个分页，见 S160 Copy Screenshot 修复）。
                if tv.isFirstResponder { tv.resignFirstResponder() }
            }
            for sub in view.subviews { clearSelection(in: sub) }
        }
        clearSelection(in: cv)

        // [S162/S163] 分页截图需要真实滚动 collectionView，但截完会恢复原 offset。旧流程
        // 把这个逐页跳动的中间态直接暴露给用户（每页 20ms，看起来像突然滚动+闪动）。
        // [S163] cv 自身背景是 clear（主题背景在 SwiftUI 后面），只盖 cv 的 snapshot 是透明
        // 的 → 下面滚动的新内容会从透明处透出来，和冻结字重叠（唐唐录屏截图证实）。
        // 改盖 **整个 window** 的 snapshotView（自带实底主题背景），所有滚动在其下发生；
        // 恢复原 offset/layout 后异步移除，用户看到原位置不动。
        if let window = cv.window,
           let frozen = window.snapshotView(afterScreenUpdates: true) {
            frozen.frame = window.bounds
            frozen.isUserInteractionEnabled = false
            window.addSubview(frozen)
            freezeOverlay = frozen
        } else if let superview = cv.superview,
                  let frozen = cv.snapshotView(afterScreenUpdates: true) {
            // cv 无 window 的极少数路径退用宿主快照，再垫一层页面背景色避免透明穿透。
            let host = UIView(frame: cv.frame)
            host.backgroundColor = UIColor.systemBackground
            host.addSubview(frozen)
            frozen.frame = host.bounds
            host.isUserInteractionEnabled = false
            superview.insertSubview(host, aboveSubview: cv)
            freezeOverlay = host
        }
        if freezeOverlay == nil {
            AppLogger.shared.warn("[LongPress] snapshot freeze overlay unavailable", category: "Chat")
        }

        // [S160] iOS 26 的滚动边缘效果（导航栏/输入栏下方的软模糊）是 scrollView 内的
        // 固定屏幕叠层：分页截图时每滚一页就会再截进一次，长图出现等距白块。分页期间
        // 临时隐藏它，做完原样恢复（用户看到的界面不变）。
        if #available(iOS 26.0, *) {
            savedTopEdgeHidden = cv.topEdgeEffect.isHidden
            savedBottomEdgeHidden = cv.bottomEdgeEffect.isHidden
            cv.topEdgeEffect.isHidden = true
            cv.bottomEdgeEffect.isHidden = true
        }

        let background = UIColor.systemBackground.resolvedColor(with: cv.traitCollection)
        let screenScale = max(1, cv.traitCollection.displayScale)
        let scale = min(screenScale, max(1, 16000 / totalHeight))
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard

        var slices: [(image: UIImage, y: CGFloat)] = []
        var cursor = startY
        var lastVisibleTop = -CGFloat.greatestFiniteMagnitude
        var pages = 0
        while cursor < endY - 0.5, pages < 200 {
            pages += 1
            cv.setContentOffset(CGPoint(x: savedOffset.x, y: cursor - top), animated: false)
            cv.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            cv.layoutIfNeeded()

            let visibleTop = max(cursor, cv.contentOffset.y + top)
            if visibleTop <= lastVisibleTop + 0.2 && pages > 1 { break }
            lastVisibleTop = visibleTop
            let visibleBottom = min(endY, cv.contentOffset.y + top + viewport)
            let sliceHeight = visibleBottom - visibleTop
            guard sliceHeight > 0.5 else { break }
            // [S161] `drawHierarchy(in:)` 的 rect 是**目标区**不是源裁剪区（旧实现传了
            // 偏移的 localRect，结果每页只把可视屏顶部 viewport−top 的高度塞进画布：
            // 开头残留上一条消息、底部缺一段，跨页重复/空白＝唐唐反馈的「变形」）。
            // 正确做法：先把当前整屏可视层级按 1:1 渲染进与视口同大的图，再自己裁
            // y=visibleTop−offset 的 sliceHeight 条带（CGImage.cropping 用像素坐标）。
            let screenSize = cv.bounds.size
            let full = UIGraphicsImageRenderer(size: screenSize, format: format).image { ctx in
                background.setFill()
                ctx.fill(CGRect(origin: .zero, size: screenSize))
                cv.drawHierarchy(in: CGRect(origin: .zero, size: screenSize),
                                 afterScreenUpdates: true)
            }
            let cropY = visibleTop - cv.contentOffset.y
            let cropPixels = CGRect(x: 0,
                                    y: cropY * full.scale,
                                    width: cv.bounds.width * full.scale,
                                    height: sliceHeight * full.scale)
            guard let cropped = full.cgImage?.cropping(to: cropPixels) else { break }
            let slice = UIImage(cgImage: cropped, scale: full.scale, orientation: .up)
            slices.append((slice, visibleTop - startY))
            cursor = visibleBottom
            if cursor >= endY - 0.5 { break }
        }
        guard !slices.isEmpty else { return nil }
        AppLogger.shared.info(
            "[LongPress] snapshotRows rows=\(firstRow)...\(lastRow) total=\(Int(totalHeight))"
                + " viewport=\(Int(viewport)) top=\(Int(top))"
                + " scale=\(String(format: "%.2f", scale)) slices=\(slices.count)",
            category: "Chat")
        let size = CGSize(width: cv.bounds.width, height: totalHeight)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for slice in slices {
                slice.image.draw(in: CGRect(x: 0, y: slice.y,
                                            width: cv.bounds.width, height: slice.image.size.height))
            }
        }
    }

    /// [S71] 放宽的「在底部附近」判定：`.automatic` 安全区把 adjusted bottom 从
    /// 92 切到 58 时 UIScrollView 会自行把 offset 调低 34pt，离底 34 不是用户滚走了。
    /// 4pt 的严格贴底判据会误判成「用户离开底部」→ 永不安排键盘收尾滚动。
    func isNearBottom(tolerance: CGFloat = 80) -> Bool {
        guard let cv = collectionView, let table else { return true }
        let maxOffset = max(-insets.top, table.total + insets.bottom - cv.bounds.height)
        return maxOffset - cv.contentOffset.y <= tolerance
    }

    /// 只读判定：视口顶部那行的稳定 id，用作锚点意图的输入。
    func anchorRowID(in table: RowTable) -> String? {
        guard let cv = collectionView, !table.offsets.isEmpty else { return nil }
        let index = table.index(atY: cv.contentOffset.y + insets.top)
        return table.rows[index].id
    }

    /// 由意图与几何推出**目标 offset**（已夹紧），调用方直接写一次。
    private func adjustment(intent: Intent, oldTable: RowTable?, newTable: RowTable?,
                            oldInsets: Insets, newInsets: Insets, cv: UICollectionView) -> CGFloat {
        let current = cv.contentOffset.y
        let minOffset = -newInsets.top
        let total = newTable?.total ?? 0
        let maxOffset = max(minOffset, total + newInsets.bottom - cv.bounds.height)

        var target = current
        switch intent {
        case .none:
            break
        case .pinBottom:
            target = maxOffset
        case .keepAnchor(let rowID):
            if let old = oldTable, let new = newTable,
               let oldIndex = old.rows.firstIndex(where: { $0.id == rowID }),
               let newIndex = new.rows.firstIndex(where: { $0.id == rowID }) {
                target = current + new.offsets[newIndex] - old.offsets[oldIndex]
            } else {
                target = current + (total - (oldTable?.total ?? 0))
                    + (newInsets.bottom - oldInsets.bottom)
            }
        }
        return min(max(target, minOffset), maxOffset)
    }
}
