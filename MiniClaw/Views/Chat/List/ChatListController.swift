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
        collectionView.register(ChatRowCell.self, forCellWithReuseIdentifier: ChatRowCell.reuseID)
        collectionView.dataSource = self
        view.addSubview(collectionView)
        scroll = ChatScrollAuthority(collectionView: collectionView, layout: listLayout)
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
        collectionView.frame = view.bounds
        let width = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        guard width != table?.textWidth else { return }
        rebuild(intent: .pinBottom)
    }

    /// 外部状态变化（发送、流式帧、终态）统一走这里刷新，意图由调用方给出。
    func refresh(intent: ChatScrollAuthority.Intent) {
        rebuild(intent: intent)
    }

    /// 唯一的建表入口：宽度来自唯一口径，高度来自唯一权威，位置来自唯一滚动权威。
    private func rebuild(intent: ChatScrollAuthority.Intent) {
        let runtime = AppState.shared?.chatRuntimes[session.id]
        let sources = ChatSnapshot.sources(session: session, runtime: runtime)
        let rows = RowProjection.rows(from: sources)
        let textWidth = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        let newTable = HeightAuthority.buildTable(rows: rows, textWidth: textWidth, style: style)
        table = newTable
        collectionView.reloadData()
        scroll?.commit(table: newTable, insets: currentInsets(), intent: intent)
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
        collectionView.reloadData()
        let intent: ChatScrollAuthority.Intent
        if pinned { intent = .pinBottom }
        else if let anchorID { intent = .keepAnchor(rowID: anchorID) }
        else { intent = .none }
        scroll?.commit(table: newTable, intent: intent)
    }

    /// inset 只是「意图的输入」，真正的写入由 ChatScrollAuthority 完成。
    private func currentInsets() -> ChatScrollAuthority.Insets {
        ChatScrollAuthority.Insets(top: view.safeAreaInsets.top,
                                   bottom: view.safeAreaInsets.bottom
                                       + ChatLayoutMetrics.inputBarHeight + 8)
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
        cell.onThinkingTap = { [weak self] text in
            self?.presentDetail(title: String(localized: "show_thinking_process"),
                                sections: [.init(title: "", body: text)])
        }
        cell.onToolTap = { [weak self] details in self?.presentTools(details) }
        return cell
    }

    private func presentTools(_ details: [ToolDetail]) {
        var sections: [ChatDetailController.Section] = []
        for (index, detail) in details.enumerated() {
            let prefix = details.count > 1 ? "#\(index + 1) \(detail.name)" : detail.name
            var body = String(localized: "status") + ": " + toolStatus(detail)
            if let duration = detail.duration {
                body += "\n" + String(localized: "tool_detail_duration")
                    + ": \(String(format: "%.2f", duration))s"
            }
            sections.append(.init(title: prefix + "\n" + String(localized: "tool_detail_arguments"),
                                  body: detail.arguments.isEmpty ? "—" : detail.arguments))
            sections.append(.init(title: String(localized: "tool_detail_result"),
                                  body: body + "\n\n" + (detail.resultText.isEmpty
                                                         ? String(localized: "no_output") : detail.resultText)))
        }
        presentDetail(title: details.first?.name ?? String(localized: "tool_calls"), sections: sections)
    }

    private func toolStatus(_ detail: ToolDetail) -> String {
        if detail.wasInterrupted { return String(localized: "interrupted") }
        return detail.success ? String(localized: "completed") : String(localized: "replying")
    }

    private func presentDetail(title: String, sections: [ChatDetailController.Section]) {
        let navigation = UINavigationController(
            rootViewController: ChatDetailController(title: title, sections: sections))
        navigation.modalPresentationStyle = .pageSheet
        present(navigation, animated: true)
    }
}
