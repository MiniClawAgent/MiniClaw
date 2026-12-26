import UIKit

/// 会话列表容器：把消息投影成行表，交给只读布局与唯一滚动权威。
/// 本类不计算高度、不写 contentOffset、不写 contentInset。
@MainActor
final class ChatListController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    private let session: ChatSession
    private let style: ChatTextStyle
    private let listLayout = ChatListLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: listLayout)
    private var scroll: ChatScrollAuthority?
    private var table: RowTable?
    private var streamBinding: ChatStreamBinding?
    private var keyboardMetrics: ChatKeyboardMetrics?
    /// 输入栏上方的配件带高度（排队气泡等），由 SwiftUI 侧显式传入。
    private var accessoryBandHeight: CGFloat = 0
    /// 输入栏顶边在屏幕坐标系的位置（0 = 尚未实测）。
    private var inputBarTop: CGFloat = 0
    private var viewport: ChatViewportMetrics?
    /// SwiftUI 侧发送代际；只用于避免重复刷新。
    var lastRevision: Int = 0
    /// [S232] 用户已点「压缩上下文」、摘要尚在生成时的锚点消息；由 ChatView 同步注入。
    var preCompactingAnchorID: UUID?
    /// [S105] 开发者实验输入开关：为 true 时 contentInsetAdjustmentBehavior=.never，
    /// 上下安全区由 currentInsets 手动折算进 inset；避免键盘 safe area 变化时系统
    /// 自动把 offset 拨 34（从附件面板切回键盘“弹一下”的根）。
    private var experimentalInput: Bool
    /// [S122] 子代理详情复用同一个列表渲染器时关闭主会话流式订阅（它有自己的 conversation 更新源）。
    private let bindStream: Bool
    /// [S122] 搜索结果点击带来的目标 messageID（等待表就绪后一次性滚动）。
    private var pendingScrollTarget: UUID?
    /// [S124] 同一跳转的搜索词：优先定位到正文包含搜索词的行（否则 header 会把正文甩屏外）。
    private var pendingScrollQuery: String?
    /// [S127] 搜索定位成功时 +1。viewport.onChange 的 async applyInsets 若是在
    /// 搜索定位**之前**捕获的 intent=pinBottom，会在定位之后把 offset 静默拉回底部
    /// （10:16:47 日志：.327 Search→332.3，随后无 commit 日志，.466 Keyboard oldOffset 已 4038）。
    /// 回调携带捕获时的 epoch；epoch 变了且 intent 是 pinBottom 时改用“当下”的 keepAnchor。
    private var scrollEpoch: UInt64 = 0
    /// 滚动完成后通知 SwiftUI 清掉 AppState.scrollToMessageID（一次性消费）。
    var onScrollTargetConsumed: (() -> Void)?
    /// [S146] 挂在 collectionView 的持久指示器点击手势，不随流式 reloadData 重建 cell 而丢。
    private var indicatorTap: UITapGestureRecognizer?
    /// [S154] 长按菜单动作 → ChatView（编辑需回填输入框与焦点，重试/折叠/重跑需刷新 revision）。
    var onEditMessage: ((UUID) -> Void)?
    var onRetryMessage: ((UUID) -> Void)?
    var onCompactAbove: ((UUID) -> Void)?
    var onRerunFromHere: ((UUID) -> Void)?

    init(session: ChatSession, style: ChatTextStyle, experimentalInput: Bool = false,
         bindStream: Bool = true) {
        self.session = session
        self.style = style
        self.experimentalInput = experimentalInput
        self.bindStream = bindStream
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 背景由 SwiftUI 侧的 ThemeBackground 铺满，控制器与列表都保持透明（顶部/底部穿透）。
        view.backgroundColor = .clear
        collectionView.backgroundColor = .clear
        // [S70] 照 Minis：系统 keyboard safe area 自己改 adjustedContentInset；
        // bottom 只固定放输入栏高度，不再随键盘高度重算。
        collectionView.contentInsetAdjustmentBehavior = experimentalInput ? .never : .automatic
        // 系统交互式下滑收键盘：不禁用列表 pan，不另装手势，不与滚动权威打架。
        collectionView.keyboardDismissMode = .interactive
        collectionView.register(ChatRowCell.self, forCellWithReuseIdentifier: ChatRowCell.reuseID)
        collectionView.dataSource = self
        collectionView.delegate = self
        view.addSubview(collectionView)
        let indicatorTap = UITapGestureRecognizer(target: self, action: #selector(handleIndicatorTap(_:)))
        indicatorTap.cancelsTouchesInView = false
        indicatorTap.delegate = self
        collectionView.addGestureRecognizer(indicatorTap)
        self.indicatorTap = indicatorTap
        // [S212] 在第一次上屏前就关掉 iOS26 系统 topEdgeEffect；此前放到 viewDidAppear，
        // 首页推入会话时它会先显示一层硬材质，转场结束才消失。
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.isHidden = true
        }
        scroll = ChatScrollAuthority(collectionView: collectionView, layout: listLayout)
        let keyboard = ChatKeyboardMetrics(referenceView: collectionView)
        keyboardMetrics = keyboard
        // [S69] 键盘的 safe area 交给 SwiftUI：它在键盘动画里压缩本控制器 view 的高度。
        // 不再监听 keyboard willChange 的瞬间直接改 inset（那是旧双轨冲突的来源）。
        keyboard.start()
        if bindStream {
            let binding = ChatStreamBinding(sessionID: session.id,
                                            onFrame: { [weak self] in self?.rebuildTail() },
                                            onTerminal: { [weak self] in self?.rebuildAtTerminal() })
            streamBinding = binding
            binding.start()
        }
    }

    /// [S212] 把列表注册给系统导航栏：滚到顶部用透明 scrollEdgeAppearance，滑到栏下切材质。
    /// 必须在转场开始前（viewWillAppear）完成；以前在 viewDidAppear 才做，首页推入会话时
    /// 导航栏会先用默认材质遮罩，动画结束才切换成透明（录屏里“一瞬的遮挡”）。
    private func registerAsTopScrollViewIfPossible() {
        var host: UIViewController? = self
        while let current = host {
            if let navigation = current.navigationController {
                navigation.setContentScrollView(collectionView, for: .top)
                return
            }
            host = current.parent
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        registerAsTopScrollViewIfPossible()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 兜底：若 viewWillAppear 时父导航还没接好，这里再补一次。
        registerAsTopScrollViewIfPossible()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 意图快照必须早于任何几何写入（事后判定会被新 bounds 影响）。
        let wasPinned = scroll?.isNearBottom() ?? true
        let intent = intentForInsetChange()
        let oldHeight = collectionView.bounds.height
        let oldOffset = collectionView.contentOffset.y
        // [S73] 进 viewDidLayout 时 contentOffset 可能已被自动安全区拨过 34pt；
        // 用「变化前几何 + 变化前 insets」算出旧的底部位置作为还原起点（更可靠）。
        let oldMax = scroll?.maxOffset ?? oldOffset
        collectionView.frame = view.bounds
        // 键盘事实不变但几何变了，按当前几何重推遮挡量，不缓存推导值。
        let occlusionChanged = keyboardMetrics?.recompute() ?? false
        let width = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        let heightChanged = abs(collectionView.bounds.height - oldHeight) > 0.5
        if width != table?.textWidth {
            rebuild(intent: intent)
        } else if heightChanged {
            // [S72] 系统改高度时 UIScrollView 的自动安全区会先把 offset 拨 34pt（下沉），
            // 收起时还会先把 offset clamp 到新 max（直接跳下）。所以在 frame 写入前把
            // 旧 offset 存下来，高度变完 + syncAutoInsets 之后先还原它，再立刻基于新
            // inset 滚到底：一次 UIScrollView 动画，不再等 0.3s 的空档。
            scroll?.syncAutoInsets()
            if experimentalInput {
                // [S106] .never 后系统不再把新 safeBottom 自动(add)进 adjustedContentInset。
                // 874→840 时 currentInsets 里本来就是手动带 safe；但 840→874（键盘→面板）
                // 时我们只 syncAutoInsets 读到旧 contentInset429，safeBottom 34 没机会重算，
                // max 变3092→settle 动画往下掉34（S105 日志 settleNext target=3092）。
                // 所以在 settle 之前立刻用 currentInsets() 重写 contentInset，再走原逻辑。
                scroll?.commit(insets: currentInsets(), intent: wasPinned ? .pinBottom : intent)
            }
            if wasPinned { scroll?.settleKeyboardChange(restoringOffset: oldMax) }
            AppLogger.shared.info(
                "[Keyboard] safeArea h=\(String(format: "%.0f", oldHeight))→\(String(format: "%.0f", collectionView.bounds.height))"
                    + " adjBottom=\(String(format: "%.1f", collectionView.adjustedContentInset.bottom))"
                    + " insetBottom=\(String(format: "%.1f", collectionView.contentInset.bottom))"
                    + " oldOffset=\(String(format: "%.1f", oldOffset))"
                    + " oldMax=\(String(format: "%.1f", oldMax))"
                    + " offset=\(String(format: "%.1f", collectionView.contentOffset.y))"
                    + " pinned=\(wasPinned) total=\(String(format: "%.0f", table?.total ?? 0))",
                category: "Keyboard")
        } else if occlusionChanged {
            applyInsets(intent)
        }
    }

    /// 外部状态变化（发送、流式帧、终态）统一走这里刷新，意图由调用方给出。
    func refresh(intent: ChatScrollAuthority.Intent) {
        rebuild(intent: intent)
    }

    /// [S122] 子代理详情/被动刷新：贴底时继续跟随，用户上滑阅读时保持当前锚点，
    /// 不因为每批流式词元就把人拖回底部。
    func refreshPreservingReading() {
        rebuild(intent: intentForInsetChange())
    }

    /// 绑定几何事实源：输入栏每次移动都直接触发一次 inset 重算，不经 SwiftUI 往返。
    func attach(_ metrics: ChatViewportMetrics) {
        self.viewport = metrics
        metrics.onChange = { [weak self] in
            guard let self else { return }
            // [S97] 意图必须在 barTop 改变前定：新 inset 是把“原来贴底”的 offset 变离底
            // 的，延时到 async 再判 isPinnedToBottom 必然 false → keepAnchor，消息不跟随。
            // 在 onChange（barTop 已变、但 scroll 的 inset/offset 仍是旧状态）先拍意图。
            let intent = self.intentForInsetChange()
            let capturedEpoch = self.scrollEpoch
            // 延后一拍：SwiftUI 调 safe area 时 viewDidLayoutSubviews 会先按新高度提交，
            // 这里再补同一目标不会重复动画。
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.scrollEpoch != capturedEpoch, case .pinBottom = intent {
                    // [S127] 捕获 pinBottom 后发生了搜索定位：不能把用户拉回底部。
                    // 用此刻的 intent（当前在搜索命中处→keepAnchor）补 inset。
                    let fresh = self.intentForInsetChange()
                    AppLogger.shared.info("[Search] protectAfterJump stale=pinBottom → fresh=\(String(describing: fresh))", category: "Scroll")
                    self.applyInsets(fresh)
                } else {
                    self.applyInsets(intent)
                }
            }
        }
        // [S108] CADisplayLink tick 里同步应用（不在 layout 中，没有重入风险）：
        // 去掉每个 tick 的 DispatchQueue.main.async，缩短一帧延迟。
        metrics.onAnimationTick = { [weak self] in
            guard let self else { return }
            self.applyInsets(self.intentForInsetChange())
        }
        inputBarTop = metrics.barTop
    }

    /// 配件带高度变化：一次提交，只改 inset，不重建行表（唯一写点仍是 ChatScrollAuthority）。
    func setViewportInsets(bandHeight: CGFloat) {
        guard abs(bandHeight - accessoryBandHeight) > 0.5 else { return }
        accessoryBandHeight = bandHeight
        applyInsets(intentForInsetChange())
    }

    /// inset 变化前先取一次贴底/锚点，避免事后判定被新 bounds 影响（旧实现的坑）。
    /// [S102] 用 80pt 容差（同 viewDidLayoutSubviews 的 wasPinned）而不是 4pt 严判：
    /// S101 日志 23:09:41：viewDidLayout 已经把 height 874→840（maxOffset 2752→2820），
    /// 而 offset 还停在 2786（差34）→ isPinnedToBottom 4pt 判 false → viewport.onChange
    /// 的 keepAnchor 把 settle 顶掉，keyboard 新 inset 到了也不贴底。34 是视图高度差，
    /// 不是用户滚走了，80 容差应判 pinBottom。
    private func intentForInsetChange() -> ChatScrollAuthority.Intent {
        guard let scroll, scroll.isNearBottom(tolerance: 80) else {
            if let table, let anchor = scroll?.anchorRowID(in: table) {
                return .keepAnchor(rowID: anchor)
            }
            return .none
        }
        return .pinBottom
    }

    private func applyInsets(_ intent: ChatScrollAuthority.Intent) {
        scroll?.commit(insets: currentInsets(), intent: intent)
    }

    /// 唯一的建表入口：宽度来自唯一口径，高度来自唯一权威，位置来自唯一滚动权威。
    private func rebuild(intent: ChatScrollAuthority.Intent) {
        let runtime = AppState.shared?.chatRuntimes[session.id]
        let sources = ChatSnapshot.sources(session: session, runtime: runtime)
        let rows = RowProjection.rows(from: sources, showThinking: SettingsStore.shared.settings.chat.showThinking,
                                      compactAnchorID: session.compactAnchorID,
                                      preCompactingAnchorID: preCompactingAnchorID)
        let textWidth = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        let newTable = HeightAuthority.buildTable(rows: rows, textWidth: textWidth, style: style,
                                                  sessionID: session.id)
        table = newTable
        RenderHealth.shared.noteTable(newTable, isPatch: false, sessionID: session.id)
        // 先装表（唯一写点）再 reload：布局永远不会读到旧表，也不会一帧两次 pass。
        scroll?.commit(table: newTable, insets: currentInsets(), intent: intent)
        collectionView.reloadData()
        // [S93] 证据：15:01:17.838 commit(pinBottom) 后 offset=1419，18.719 第一个流式帧
        // 却读到 before=1079（1419-340，没有走 commit），于是 pinned=false 走了
        // keepAnchor(status) 一路锁在上方，直到完成时才被 revision 的 rebuild 拉回底。
        // reloadData 后布局可能改 contentOffset；对 pinBottom 意图在 reload+layout 后
        // 再按权威的 maxOffset 钉一次（无偏移时是 no-op）。
        if case .pinBottom = intent {
            collectionView.layoutIfNeeded()
            let before = collectionView.contentOffset.y
            scroll?.scrollToBottom(animated: false)
            let after = collectionView.contentOffset.y
            if abs(before - after) > 0.5 {
                AppLogger.shared.info(
                    "[Scroll] postReload repin before=\(String(format: "%.1f", before))"
                        + " after=\(String(format: "%.1f", after))"
                        + " target=\(String(format: "%.1f", scroll?.maxOffset ?? 0))",
                    category: "Scroll")
            }
        }
        // [S122] 若来自搜索结果：初始内容建好后一次性滚到命中消息（优先于贴底）。
        attemptPendingScroll()
    }

    /// [S144] 终态刷新不能再无条件 pinBottom——回调每轮开始/结束/runtime 载入都会到。
    /// 遵循「手势打断即停跟随」：用户已上滑阅读（或正拖着）时保留当前锚点；
    /// 只有仍贴着底时才显式贴底（普通完成场景观感不变）。
    private func rebuildAtTerminal() {
        let following = (scroll?.isPinnedToBottom ?? true) && !(scroll?.isUserInteracting ?? false)
        if following {
            rebuild(intent: .pinBottom)
        } else if let table, let scroll, let anchor = scroll.anchorRowID(in: table) {
            rebuild(intent: .keepAnchor(rowID: anchor))
        } else {
            rebuild(intent: .none)
        }
    }

    /// 流式合批帧：只让 HeightAuthority 重算变化行，锚点/贴底意图交给唯一滚动权威。
    private func rebuildTail() {
        guard let old = table else {
            rebuild(intent: .pinBottom)
            return
        }
        let runtime = AppState.shared?.chatRuntimes[session.id]
        let rows = RowProjection.rows(from: ChatSnapshot.sources(session: session, runtime: runtime), showThinking: SettingsStore.shared.settings.chat.showThinking,
                                      compactAnchorID: session.compactAnchorID,
                                      preCompactingAnchorID: preCompactingAnchorID)
        let anchorID = scroll?.anchorRowID(in: old)
        // [S144] 用户正在拖动/已离开底部时不能 pin：手指拖动期间的新帧不再抢回底部。
        let pinned = (scroll?.isPinnedToBottom ?? true) && !(scroll?.isUserInteracting ?? false)
        let newTable = HeightAuthority.patch(table: old, rows: rows, style: style,
                                             sessionID: session.id)
        table = newTable
        RenderHealth.shared.noteTable(newTable, isPatch: true, sessionID: session.id)
        let intent: ChatScrollAuthority.Intent
        if pinned { intent = .pinBottom }
        else if let anchorID { intent = .keepAnchor(rowID: anchorID) }
        else { intent = .none }
        scroll?.commit(table: newTable, intent: intent)
        collectionView.reloadData()
    }

    /// inset 只是「意图的输入」，真正的写入由 ChatScrollAuthority 完成。
    /// 开发者选项切换实验输入形态时同步切换 inset 结算方式，并立即重算一次 inset。
    func setExperimentalInput(_ enabled: Bool) {
        guard experimentalInput != enabled else { return }
        experimentalInput = enabled
        collectionView.contentInsetAdjustmentBehavior = enabled ? .never : .automatic
        applyInsets(intentForInsetChange())
    }

    /// [S122] 接收首页搜索结果的目标消息；表就绪后定位到该消息首行。
    /// 与旧实现同语义：点搜索结果是「用户开始浏览」，不能让初始 pinBottom 把它拽回底部。
    func setScrollTarget(_ messageID: UUID?, searchQuery: String? = nil) {
        pendingScrollTarget = messageID
        pendingScrollQuery = searchQuery
        attemptPendingScroll()
    }

    private func attemptPendingScroll() {
        guard let target = pendingScrollTarget else { return }
        guard let table, !table.rows.isEmpty, !collectionView.bounds.isEmpty else { return }
        let candidates = table.rows.enumerated().filter { $0.element.messageID == target }
        guard !candidates.isEmpty else {
            AppLogger.shared.warn("[Search] scrollToMessage miss id=\(target.uuidString.prefix(8)) rows=\(table.rows.count)", category: "Scroll")
            pendingScrollTarget = nil
            pendingScrollQuery = nil
            DispatchQueue.main.async { [weak self] in self?.onScrollTargetConsumed?() }
            return
        }
        // [S125] 只在**可见正文行**里匹配搜索词。.indicators 行的 markdown 存的是
        // 思考全文（隐藏，只给 live sheet 用）——若把 thinking 的命中当正文，就会滚到
        // 深度思考胶囊行（10:04:52 FD36A5FF 的 sample 正是这样：thinking 里命中、但用户
        // 看不到那段文字）。HomeView 搜的是 message.content，故正文行必须同口径。
        let textCandidates = candidates.filter {
            if case .assistantText = $0.element.kind { return true }
            if case .userText = $0.element.kind { return true }
            return false
        }
        let query = pendingScrollQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var matchedTextRow = false
        var index = textCandidates.first?.offset ?? candidates[0].offset
        if !query.isEmpty,
           let hit = textCandidates.first(where: { $0.element.markdown.localizedCaseInsensitiveContains(query) }) {
            index = hit.offset
            matchedTextRow = true
        }
        pendingScrollTarget = nil
        pendingScrollQuery = nil
        collectionView.layoutIfNeeded()
        // [S123] 必须即时落位（animated:false）：搜索页收键盘在下一帧把 h840→874，
        // viewDidLayoutSubviews 的 wasPinned 取的是**画面当前 offset**；动画还没起步时
        // offset 仍是底=oldMax=1191/pinned=true → settleKeyboardChange 立即把定位还原到底
        // （09:54:46.322 定位 → .351 keyboard safeArea offset=1191 的日志实证）。
        // 非动画 setContentOffset 同步改立即值，下一帧 wasPinned=false 就不会被覆盖。
        // [S126] 大段正文一行有几千字符：S125 只把该行行首滚到顶，命中词在 100pt+
        // 以下才会出现（截图里 2026-12-19 就是这样）。这里在同一份 TextKitLayout 里
        // 求「命中词所在 lineFragment 的 minY」，把目标变成行内精确位置；userText
        // 的文本绘制还额外下移 bubblePaddingV，需要一起加。留 12pt 上边距避免贴住顶栏。
        var insideRowY: CGFloat = 0
        var hitLineFound = false
        if matchedTextRow, table.layouts.indices.contains(index),
           let layout = table.layouts[index],
           let hit = layout.topOffsetOfFirstMatch(query) {
            let row = table.rows[index]
            let userBubblePad: CGFloat
            if case .userText = row.kind { userBubblePad = ChatLayoutMetrics.bubblePaddingV }
            else { userBubblePad = 0 }
            insideRowY = hit + userBubblePad
            hitLineFound = true
        }
        let desiredInside = hitLineFound ? max(0, insideRowY - 12) : 0
        let targetY = scroll?.scroll(toRowAt: index, additionalOffset: desiredInside, animated: false)
        scrollEpoch &+= 1
        AppLogger.shared.info("[Search] scrollToMessage id=\(target.uuidString.prefix(8)) row=\(index) matchText=\(matchedTextRow ? 1 : 0) hitLine=\(hitLineFound ? 1 : 0) insideY=\(String(format: "%.1f", desiredInside)) offset=\(String(format: "%.1f", collectionView.contentOffset.y)) target=\(String(format: "%.1f", targetY ?? -1)) insetTop=\(String(format: "%.1f", scroll?.topInset ?? -1))", category: "Scroll")
        DispatchQueue.main.async { [weak self] in self?.onScrollTargetConsumed?() }
    }

    private func currentInsets() -> ChatScrollAuthority.Insets {
        // 键盘动画/几何变化后现量一次：缓存的是视图引用，不是旧坐标。
        viewport?.refresh()
        inputBarTop = viewport?.barTop ?? 0
        // [S70] bottom 只算「输入栏自身高度 + 4」：= view 高 − 输入栏顶 − 底部安全区。
        // 键盘高度不再进 contentInset——它由 SwiftUI keyboard safe area 缩 view 高度负责；
        // automatic adjustment 再把底部安全区（34pt，键盘态为0）叠进 adjustedContentInset。
        // [S98] 从附件面板点回输入框时，键盘转场会让 view.safeAreaInsets.bottom 瞬态变成
        // 约 −337（S97 日志：874−415−(−337)+4 = 800 → 输入栏被顶到顶部再掉）。
        // safeAreaInsets 本身不可能是负值，这里夹到 ≥0，避免它把整份 bottom 撑爆。
        if view.safeAreaInsets.bottom < -0.5 {
            AppLogger.shared.warn(
                "[Inset] negative view.safeAreaInsets.bottom=\(String(format: "%.1f", view.safeAreaInsets.bottom))"
                    + " vh=\(String(format: "%.0f", view.bounds.height)) top=\(String(format: "%.1f", inputBarTop))",
                category: "Scroll")
        }
        let safeBottom = max(0, view.safeAreaInsets.bottom)
        let bottom: CGFloat
        if inputBarTop > 0 {
            // [S99] 用 collectionView 自己的 bounds 算。S98 的日志证明钳负 safeArea 仍出现
            // adjBottom=800，怀疑转场一帧里 view.bounds 与 cv.bounds 不同步（view 被
            // keyboard safe area 临时拉高到 874+337 而 cv 还没 frame=view.bounds）。
            let viewportHeight = collectionView.bounds.height
            bottom = max(0, viewportHeight - inputBarTop - safeBottom)
                + ChatLayoutMetrics.inputBarGap
            if bottom > 600 {
                AppLogger.shared.warn(
                    "[Inset] abnormal vh=\(String(format: "%.0f", view.bounds.height))"
                        + " cvh=\(String(format: "%.0f", viewportHeight))"
                        + " top=\(String(format: "%.1f", inputBarTop))"
                        + " vsafe=\(String(format: "%.1f", view.safeAreaInsets.bottom))"
                        + " cvsafe=\(String(format: "%.1f", collectionView.safeAreaInsets.bottom))"
                        + " bottom=\(String(format: "%.1f", bottom))" ,
                    category: "Scroll")
            }
        } else {
            bottom = ChatLayoutMetrics.inputBarHeight + 8
        }
        if experimentalInput {
            // .never 不再由系统加安全区：手动把上下安全区并进内容 inset（与 .automatic
            // 时的 adjustedContentInset 等值）。
            return ChatScrollAuthority.Insets(top: view.safeAreaInsets.top,
                                             bottom: bottom + safeBottom + accessoryBandHeight)
        }
        return ChatScrollAuthority.Insets(top: 0, bottom: bottom + accessoryBandHeight)
    }

    // MARK: - [S146] 指示器点击（collectionView 级持久手势）

    @objc private func handleIndicatorTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point),
              let cell = collectionView.cellForItem(at: indexPath) as? ChatRowCell else {
            AppLogger.shared.info("[IndicatorTap] miss at \(Int(point.x)),\(Int(point.y))",
                                  category: "Chat", subsystem: "Tap")
            return
        }
        // [S217] 图片/视频缩略图点击 → 复用 FilePreviewView；不用 cell 手势，避免流式 reload 丢手势。
        if let mediaURL = cell.mediaAttachmentHit(at: point, in: collectionView) {
            AppLogger.shared.info("[AttachmentTap] hit -> present \(mediaURL.lastPathComponent)",
                                  category: "Chat", subsystem: "Tap")
            ChatAttachmentPreview.present(mediaURL, from: self.view)
            return
        }
        guard let hit = cell.indicatorHit(at: point, in: collectionView) else {
            AppLogger.shared.info("[IndicatorTap] miss at \(Int(point.x)),\(Int(point.y))",
                                  category: "Chat", subsystem: "Tap")
            return
        }
        AppLogger.shared.info("[IndicatorTap] hit -> present anchor=\(hit.anchorToolID?.uuidString.prefix(8) ?? "-")",
                              category: "Chat", subsystem: "Tap")
        ChatDetailFactory.present(hit.content, session: session, from: self,
                                  anchorToolID: hit.anchorToolID)
    }

    /// 只有点中徽标才让 collectionView 级 tap 开始识别；普通正文/空白不抢，
    /// 仍由原来的文字选择宿主/滚动系统处理。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === indicatorTap else { return true }
        let point = gestureRecognizer.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point),
              let cell = collectionView.cellForItem(at: indexPath) as? ChatRowCell else { return false }
        if cell.mediaAttachmentHit(at: point, in: collectionView) != nil { return true }
        if cell.indicatorHit(at: point, in: collectionView) != nil { return true }
        if let row = table?.rows[indexPath.item], case .indicators = row.kind {
            AppLogger.shared.info("[IndicatorTap] shouldBegin miss at \(Int(point.x)),\(Int(point.y))",
                                  category: "Chat", subsystem: "Tap")
        }
        return false
    }

    // MARK: - [S154] 消息长按菜单（文字行走 ChatSelectionTextView 的 editMenuForTextIn；
    // 指示器/状态等非文字行走 Cell.canvas 的 UIContextMenuInteraction）

    private func messageMenu(for messageID: UUID) -> UIMenu? {
        guard let message = session.messages.first(where: { $0.id == messageID }) else { return nil }
        let messageIndex = session.messages.firstIndex(where: { $0.id == messageID }) ?? 0
        let busy = AppState.shared?.chatRuntimes[session.id] != nil
        var actions: [UIMenuElement] = []

        if !busy, message.role == .user, let edit = onEditMessage {
            actions.append(UIAction(title: String(localized: "Edit"),
                                    image: UIImage(systemName: "square.and.pencil")) { _ in edit(messageID) })
        }
        if !busy, let retry = onRetryMessage {
            actions.append(UIAction(title: String(localized: "Retry"),
                                    image: UIImage(systemName: "arrow.counterclockwise")) { _ in retry(messageID) })
        }
        if !busy, message.role == .assistant, !message.toolCalls.isEmpty,
           let rerun = onRerunFromHere {
            actions.append(UIAction(title: String(localized: "Re-run From Here"),
                                    image: UIImage(systemName: "arrow.counterclockwise.circle")) { _ in rerun(messageID) })
        }
        if !busy, message.role == .assistant {
            actions.append(UIAction(title: String(localized: "Copy Screenshot"),
                                    image: UIImage(systemName: "camera.viewfinder")) { [weak self] _ in
                // [S160] UIAction 执行时系统的选择菜单/放大镜仍在退场动画中；旧代码在这里
                // 立刻分页滚动并 drawHierarchy，每一页都会把固定屏幕位置的玻璃菜单糊进
                // 截图（白块，用户反馈的复制截图问题）。等菜单真正收起后再截。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.copyTurnScreenshot(for: messageID)
                }
            })
        }
        if !busy, preCompactingAnchorID == nil, messageIndex > 0, let compact = onCompactAbove {
            actions.append(UIAction(title: String(localized: "Compact Above"),
                                    image: UIImage(systemName: "arrow.down.right.and.arrow.up.left"),
                                    attributes: .destructive) { _ in compact(messageID) })
        }
        return actions.isEmpty ? nil : UIMenu(children: actions)
    }

    /// [S154]「复制截图」：把该消息所在的一整轮（前一条 user → 本条 assistant，含所有分段）
    /// 由 ChatScrollAuthority 分页截成长图并写入剪贴板。
    private func copyTurnScreenshot(for messageID: UUID) {
        guard let message = session.messages.first(where: { $0.id == messageID }),
              let idx = session.messages.firstIndex(where: { $0.id == messageID }),
              let rows = table?.rows else { return }
        let userID: UUID
        let lastID: UUID
        if message.role == .user {
            userID = message.id
            lastID = session.messages[(idx + 1)...].first(where: { $0.role == .assistant })?.id ?? messageID
        } else if message.role == .assistant {
            guard let prevUser = session.messages[..<idx].last(where: { $0.role == .user }) else { return }
            userID = prevUser.id
            lastID = messageID
        } else {
            return
        }
        guard let firstRow = rows.firstIndex(where: { $0.messageID == userID }),
              let lastRow = rows.lastIndex(where: { $0.messageID == lastID }),
              lastRow >= firstRow,
              let image = scroll?.snapshotRows(from: firstRow, through: lastRow) else {
            AppLogger.shared.warn("[LongPress] Copy Screenshot failed message=\(messageID.uuidString.prefix(8))",
                                  category: "Chat")
            return
        }
        UIPasteboard.general.image = image
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // [S163] 无可见滚动动画后给用户一个明确结果：底部的「截图已复制，可前往粘贴」轻提示。
        NotificationCenter.default.post(name: .chatScreenshotCopied, object: nil,
                                        userInfo: ["sessionID": session.id])
        AppLogger.shared.info("[LongPress] Copy Screenshot ok rows=\(firstRow)...\(lastRow) size=\(Int(image.size.width))x\(Int(image.size.height))",
                              category: "Chat")
    }

    // MARK: - UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        table?.rows.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ChatRowCell.reuseID, for: indexPath) as? ChatRowCell,
              let table, indexPath.item < table.rows.count else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: ChatRowCell.reuseID,
                                                      for: indexPath)
        }
        cell.audioBaseDirectory = SessionFileRouter.shared.sessionHostDirectory(for: session.id)
        cell.render(row: table.rows[indexPath.item],
                    layout: table.layouts[indexPath.item], style: style)
        cell.menuProvider = { [weak self] messageID in self?.messageMenu(for: messageID) }
        return cell
    }
}
