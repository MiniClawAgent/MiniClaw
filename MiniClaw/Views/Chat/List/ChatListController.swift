import UIKit

/// 会话列表容器：把消息投影成行表，交给只读布局与唯一滚动权威。
/// 本类不计算高度、不写 contentOffset、不写 contentInset。
@MainActor
final class ChatListController: UIViewController, UICollectionViewDataSource {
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
    /// [S66] 键盘展开/收起的逐帧 inset 驱动（CADisplayLink）：contentInset 不是可靠的
    /// UIView.animate 属性，只有真正每帧改它才会出现「键盘把消息推上去」的跟手效果。
    private var keyboardInsetLink: CADisplayLink?
    private var keyboardInsetStart: CFTimeInterval = 0
    private var keyboardInsetDuration: TimeInterval = 0
    private var keyboardInsetFrom = ChatScrollAuthority.Insets(top: 0, bottom: 0)
    private var keyboardInsetTo = ChatScrollAuthority.Insets(top: 0, bottom: 0)
    private var keyboardInsetIntent = ChatScrollAuthority.Intent.none

    init(session: ChatSession, style: ChatTextStyle) {
        self.session = session
        self.style = style
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 背景由 SwiftUI 侧的 ThemeBackground 铺满，控制器与列表都保持透明（顶部/底部穿透）。
        view.backgroundColor = .clear
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        // 指示器 inset 由唯一滚动权威显式写入，不让系统自动叠加另一套值。
        collectionView.automaticallyAdjustsScrollIndicatorInsets = false
        // 系统交互式下滑收键盘：不禁用列表 pan，不另装手势，不与滚动权威打架。
        collectionView.keyboardDismissMode = .interactive
        collectionView.register(ChatRowCell.self, forCellWithReuseIdentifier: ChatRowCell.reuseID)
        collectionView.dataSource = self
        view.addSubview(collectionView)
        scroll = ChatScrollAuthority(collectionView: collectionView, layout: listLayout)
        let keyboard = ChatKeyboardMetrics(referenceView: collectionView)
        keyboardMetrics = keyboard
        keyboard.onChange = { [weak self] _ in self?.applyInsetsForKeyboard() }
        keyboard.start()
        let binding = ChatStreamBinding(sessionID: session.id,
                                        onFrame: { [weak self] in self?.rebuildTail() },
                                        onTerminal: { [weak self] in self?.rebuild(intent: .pinBottom) })
        streamBinding = binding
        binding.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopKeyboardInsetAnimation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 把列表注册给系统导航栏：滚到顶部用透明 scrollEdgeAppearance，滑到栏下切材质。
        // 不自己画渐变、不强制 toolbarBackground。
        var host: UIViewController? = self
        while let current = host {
            if let navigation = current.navigationController {
                navigation.setContentScrollView(collectionView, for: .top)
                break
            }
            host = current.parent
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 意图快照必须早于任何几何写入（事后判定会被新 bounds 影响）。
        let intent = intentForInsetChange()
        let oldHeight = collectionView.bounds.height
        collectionView.frame = view.bounds
        // 键盘事实不变但几何变了，按当前几何重推遮挡量，不缓存推导值。
        let occlusionChanged = keyboardMetrics?.recompute() ?? false
        let width = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        let heightChanged = abs(collectionView.bounds.height - oldHeight) > 0.5
        if width != table?.textWidth {
            rebuild(intent: intent)
        } else if heightChanged || occlusionChanged {
            applyInsets(intent)
        }
    }

    /// 外部状态变化（发送、流式帧、终态）统一走这里刷新，意图由调用方给出。
    func refresh(intent: ChatScrollAuthority.Intent) {
        rebuild(intent: intent)
    }

    /// 绑定几何事实源：输入栏每次移动都直接触发一次 inset 重算，不经 SwiftUI 往返。
    func attach(_ metrics: ChatViewportMetrics) {
        self.viewport = metrics
        metrics.onChange = { [weak self] in
            guard let self else { return }
            // [S64] SwiftUI 的键盘安全区布局可能先于 ChatKeyboardMetrics 的系统通知回调发生：
            // 这一刻还拿不到键盘的 animationDuration/curve，若立刻 applyInsets，内容底部 inset
            // 会瞬间跳成最终键盘高度（黑块）。推迟到下一 runloop，系统通知处理完拿到动画参数
            // 后再和键盘同拍提交。
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.applyInsets(self.intentForInsetChange())
            }
        }
        inputBarTop = metrics.barTop
    }

    /// 配件带高度变化：一次提交，只改 inset，不重建行表（唯一写点仍是 ChatScrollAuthority）。
    func setViewportInsets(bandHeight: CGFloat) {
        guard abs(bandHeight - accessoryBandHeight) > 0.5 else { return }
        accessoryBandHeight = bandHeight
        applyInsets(intentForInsetChange())
    }

    private func applyInsetsForKeyboard() {
        applyInsets(intentForInsetChange())
        // 生产可见：提交**之后**记录最终几何，便于从 Release 日志核对空白来源。
        let cv = collectionView
        AppLogger.shared.info(
            "[Keyboard] occlusion=\(String(format: "%.1f", keyboardMetrics?.occlusion ?? 0))"
                + " top=\(String(format: "%.1f", cv.contentInset.top))"
                + " bottom=\(String(format: "%.1f", cv.contentInset.bottom))"
                + " adjTop=\(String(format: "%.1f", cv.adjustedContentInset.top))"
                + " adjBottom=\(String(format: "%.1f", cv.adjustedContentInset.bottom))"
                + " indicatorBottom=\(String(format: "%.1f", cv.scrollIndicatorInsets.bottom))"
                + " barTop=\(String(format: "%.1f", inputBarTop))"
                + " total=\(String(format: "%.1f", table?.total ?? 0))"
                + " offset=\(String(format: "%.1f", cv.contentOffset.y))"
                + " anim=\(String(format: "%.3f", keyboardTransitionAnimation?.duration ?? 0))"
                + " kdur=\(String(format: "%.3f", keyboardMetrics?.animationDuration ?? 0))"
                + " curve=\(keyboardMetrics?.animationCurveRaw ?? -1)",
            category: "Keyboard")
    }

    /// inset 变化前先取一次贴底/锚点，避免事后判定被新 bounds 影响（旧实现的坑）。
    private func intentForInsetChange() -> ChatScrollAuthority.Intent {
        guard let scroll, scroll.isPinnedToBottom else {
            if let table, let anchor = scroll?.anchorRowID(in: table) {
                return .keepAnchor(rowID: anchor)
            }
            return .none
        }
        return .pinBottom
    }

    private func applyInsets(_ intent: ChatScrollAuthority.Intent) {
        let newInsets = currentInsets()
        // [S66] contentInset 不是可靠的 UIView.animate 属性：S64 把 inset+offset 放进
        // UIView.animate 后，用户逐帧看仍是「高度先出、消息再弹」——inset 实际没被渐变。
        // 改为 CADisplayLink 逐帧把 inset 从旧值插到新值（每帧 commit 同时 pinBottom 重算 offset），
        // 让消息底边始终贴着输入栏顶，和键盘同一拍被「推」上去。
        if let anim = keyboardTransitionAnimation, case .pinBottom = intent {
            startKeyboardInsetAnimation(to: newInsets, intent: intent, duration: anim.duration)
        } else {
            stopKeyboardInsetAnimation()
            scroll?.commit(insets: newInsets, intent: intent)
        }
    }

    /// 键盘过渡动画窗口内（keyboardWillChangeFrame 带出的系统时长/曲线）：拿剩余时长，
    /// 跟系统键盘动画同拍插值，不再做 S63 的 0.75× 加速。窗口外返回 nil。
    private var keyboardTransitionAnimation: (duration: TimeInterval, options: UIView.AnimationOptions)? {
        guard let km = keyboardMetrics, km.animationDuration > 0, km.isKeyboardAnimating else { return nil }
        let remaining = km.animationDeadline - CACurrentMediaTime()
        return (max(0.02, remaining), km.animationCurve)
    }

    // MARK: - 键盘 inset 的逐帧动画（S66）

    private func startKeyboardInsetAnimation(to target: ChatScrollAuthority.Insets,
                                             intent: ChatScrollAuthority.Intent,
                                             duration: TimeInterval) {
        // 同一个目标/意图的重复回调（viewport.onChange、viewDidLayout）不重启动画。
        if keyboardInsetLink != nil, keyboardInsetTo == target,
           case .pinBottom = keyboardInsetIntent { return }
        stopKeyboardInsetAnimation()
        let cv = collectionView.contentInset
        let from = ChatScrollAuthority.Insets(top: cv.top, bottom: cv.bottom)
        guard from != target, duration > 0 else {
            scroll?.commit(insets: target, intent: intent)
            return
        }
        keyboardInsetFrom = from
        keyboardInsetTo = target
        keyboardInsetIntent = intent
        keyboardInsetStart = CACurrentMediaTime()
        keyboardInsetDuration = duration
        let link = CADisplayLink(target: self, selector: #selector(stepKeyboardInsetAnimation(_:)))
        link.add(to: .main, forMode: .common)
        keyboardInsetLink = link
        AppLogger.shared.info(
            "[KbAnim] start from=\(String(format: "%.1f", from.bottom)) to=\(String(format: "%.1f", target.bottom))"
                + " dur=\(String(format: "%.3f", duration)) offset=\(String(format: "%.1f", collectionView.contentOffset.y))",
            category: "Keyboard")
    }

    private func stopKeyboardInsetAnimation() {
        keyboardInsetLink?.invalidate()
        keyboardInsetLink = nil
    }

    @objc private func stepKeyboardInsetAnimation(_ link: CADisplayLink) {
        let p = min(1, max(0, (CACurrentMediaTime() - keyboardInsetStart) / keyboardInsetDuration))
        // easeInOutCubic 逼近键盘缓动；inset 与 offset 每帧一起提交 —— 底边始终钉在输入栏顶。
        let e = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
        let bottom = keyboardInsetFrom.bottom + (keyboardInsetTo.bottom - keyboardInsetFrom.bottom) * e
        let top = keyboardInsetFrom.top + (keyboardInsetTo.top - keyboardInsetFrom.top) * e
        scroll?.commit(insets: .init(top: top, bottom: bottom), intent: keyboardInsetIntent)
        AppLogger.shared.info(
            "[KbAnim] p=\(String(format: "%.2f", p)) bottom=\(String(format: "%.1f", collectionView.contentInset.bottom))"
                + " offset=\(String(format: "%.1f", collectionView.contentOffset.y))",
            category: "Keyboard")
        if p >= 1 {
            stopKeyboardInsetAnimation()
            scroll?.commit(insets: keyboardInsetTo, intent: keyboardInsetIntent)
            AppLogger.shared.info("[KbAnim] done bottom=\(String(format: "%.1f", collectionView.contentInset.bottom))", category: "Keyboard")
        }
    }

    /// 唯一的建表入口：宽度来自唯一口径，高度来自唯一权威，位置来自唯一滚动权威。
    private func rebuild(intent: ChatScrollAuthority.Intent) {
        let runtime = AppState.shared?.chatRuntimes[session.id]
        let sources = ChatSnapshot.sources(session: session, runtime: runtime)
        let rows = RowProjection.rows(from: sources)
        let textWidth = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        let newTable = HeightAuthority.buildTable(rows: rows, textWidth: textWidth, style: style,
                                                  sessionID: session.id)
        table = newTable
        // 先装表（唯一写点）再 reload：布局永远不会读到旧表，也不会一帧两次 pass。
        scroll?.commit(table: newTable, insets: currentInsets(), intent: intent)
        collectionView.reloadData()
    }

    /// 流式合批帧：只让 HeightAuthority 重算变化行，锚点/贴底意图交给唯一滚动权威。
    private func rebuildTail() {
        guard let old = table else {
            rebuild(intent: .pinBottom)
            return
        }
        let runtime = AppState.shared?.chatRuntimes[session.id]
        let rows = RowProjection.rows(from: ChatSnapshot.sources(session: session, runtime: runtime))
        let anchorID = scroll?.anchorRowID(in: old)
        let pinned = scroll?.isPinnedToBottom ?? true
        let newTable = HeightAuthority.patch(table: old, rows: rows, style: style,
                                             sessionID: session.id)
        table = newTable
        let intent: ChatScrollAuthority.Intent
        if pinned { intent = .pinBottom }
        else if let anchorID { intent = .keepAnchor(rowID: anchorID) }
        else { intent = .none }
        scroll?.commit(table: newTable, intent: intent)
        collectionView.reloadData()
    }

    /// inset 只是「意图的输入」，真正的写入由 ChatScrollAuthority 完成。
    private func currentInsets() -> ChatScrollAuthority.Insets {
        // 键盘动画/几何变化后现量一次：缓存的是视图引用，不是旧坐标。
        viewport?.refresh()
        inputBarTop = viewport?.barTop ?? 0
        let cvBottom = collectionView.convert(collectionView.bounds, to: nil).maxY
        // 唯一事实：量到的输入栏顶边。内容底边落在它上方一个固定小间距。
        // 首帧未实测时用键盘遮挡+安全区兜底，之后绝不再拼这几个量。
        let bottom: CGFloat
        if inputBarTop > 0 {
            bottom = max(0, cvBottom - inputBarTop) + ChatLayoutMetrics.inputBarGap
        } else {
            let keyboard = keyboardMetrics?.occlusion ?? 0
            let safeBottom = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
            bottom = keyboard + (keyboard > 0 ? 0 : safeBottom)
                + accessoryBandHeight + ChatLayoutMetrics.inputBarHeight + 8
        }
        return ChatScrollAuthority.Insets(top: view.safeAreaInsets.top,
                                         bottom: bottom + accessoryBandHeight)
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
        cell.render(row: table.rows[indexPath.item],
                    layout: table.layouts[indexPath.item], style: style)
        cell.onIndicatorTap = { [weak self] content in
            guard let self else { return }
            ChatDetailFactory.present(content, from: self)
        }
        return cell
    }
}
