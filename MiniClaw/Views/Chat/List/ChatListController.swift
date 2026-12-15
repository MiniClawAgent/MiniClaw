import UIKit

/// 会话列表容器：把消息投影成行表，交给只读布局与唯一滚动权威。
/// 本类不计算高度、不写 contentOffset、不写 contentInset。
@MainActor
final class ChatListController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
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
    /// 输入栏实测高度（多行文本/缩略图会变），同一入口传入。
    private var barHeight: CGFloat = ChatLayoutMetrics.inputBarHeight
    /// 交互收键盘期间的待结算标记：同一手势只让一套机制写距离。
    private var pendingKeyboardInsets = false
    /// SwiftUI 侧发送代际；只用于避免重复刷新。
    var lastRevision: Int = 0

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
        // 系统交互式下滑收键盘：不禁用列表 pan，不另装手势，不与滚动权威打架。
        collectionView.keyboardDismissMode = .interactive
        collectionView.register(ChatRowCell.self, forCellWithReuseIdentifier: ChatRowCell.reuseID)
        collectionView.dataSource = self
        collectionView.delegate = self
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

    /// 底部几何变化：一次提交，只改 inset，不重建行表（唯一写点仍是 ChatScrollAuthority）。
    func setViewportInsets(bandHeight: CGFloat, inputBarHeight: CGFloat) {
        let changed = abs(bandHeight - accessoryBandHeight) > 0.5
            || abs(inputBarHeight - barHeight) > 0.5
        guard changed else { return }
        accessoryBandHeight = bandHeight
        barHeight = inputBarHeight
        applyInsets(intentForInsetChange())
    }

    private func applyInsetsForKeyboard() {
        // .interactive 收键盘时系统也在改 offset/键盘帧；拖动期间本侧不提交，
        // 等手势结束再按最终几何一次性对齐，避免两套机制同时写同一个量。
        guard !collectionView.isDragging, !collectionView.isDecelerating else {
            pendingKeyboardInsets = true
            return
        }
        // 生产可见：键盘抬起/收起时留一条遮挡量与最终 inset，便于从 Release 日志核对根因。
        let insets = currentInsets()
        AppLogger.shared.info(
            "[Keyboard] occlusion=\(String(format: "%.1f", keyboardMetrics?.occlusion ?? 0))"
                + " bottomInset=\(String(format: "%.1f", insets.bottom))",
            category: "Keyboard")
        applyInsets(intentForInsetChange())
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
        scroll?.commit(insets: currentInsets(), intent: intent)
    }

    private func flushPendingKeyboardInsets() {
        guard pendingKeyboardInsets else { return }
        pendingKeyboardInsets = false
        applyInsets(intentForInsetChange())
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { flushPendingKeyboardInsets() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        flushPendingKeyboardInsets()
    }

    /// 唯一的建表入口：宽度来自唯一口径，高度来自唯一权威，位置来自唯一滚动权威。
    private func rebuild(intent: ChatScrollAuthority.Intent) {
        let runtime = AppState.shared?.chatRuntimes[session.id]
        let sources = ChatSnapshot.sources(session: session, runtime: runtime)
        let rows = RowProjection.rows(from: sources)
        let textWidth = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        let newTable = HeightAuthority.buildTable(rows: rows, textWidth: textWidth, style: style)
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
        let newTable = HeightAuthority.patch(table: old, rows: rows, style: style)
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
        let keyboard = keyboardMetrics?.occlusion ?? 0
        // window 口径的稳定安全区：键盘态容器瞬时态不影响它。
        let safeBottom = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
        let safeContribution = keyboard > 0 ? 0 : safeBottom
        return ChatScrollAuthority.Insets(
            top: view.safeAreaInsets.top,
            bottom: keyboard + safeContribution + accessoryBandHeight
                + barHeight + 8)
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
