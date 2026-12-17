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
        // [S69] 键盘的 safe area 交给 SwiftUI：它在键盘动画里压缩本控制器 view 的高度。
        // 不再监听 keyboard willChange 的瞬间直接改 inset（那是旧双轨冲突的来源）。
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
        } else if heightChanged {
            // [S69] 高度变化（SwiftUI 的 keyboard safe area 压/放本 view）后一次 UIScrollView
            // 动画贴底：不再自己逐帧改 inset，也不重启第二套动画。
            applyInsets(intent, animated: true)
        } else if occlusionChanged {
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
            // 延后一拍：SwiftUI 调 safe area 时 viewDidLayoutSubviews 会先按新高度提交，
            // 这里再补同一目标不会重复动画。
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

    private func applyInsets(_ intent: ChatScrollAuthority.Intent, animated: Bool = false) {
        let insets = currentInsets()
        if animated {
            AppLogger.shared.info(
                "[Keyboard] safeArea h=\(String(format: "%.0f", collectionView.bounds.height))"
                    + " top=\(String(format: "%.1f", insets.top)) bottom=\(String(format: "%.1f", insets.bottom))"
                    + " offset=\(String(format: "%.1f", collectionView.contentOffset.y))"
                    + " total=\(String(format: "%.0f", table?.total ?? 0))",
                category: "Keyboard")
        }
        scroll?.commit(insets: insets, intent: intent, animated: animated)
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
