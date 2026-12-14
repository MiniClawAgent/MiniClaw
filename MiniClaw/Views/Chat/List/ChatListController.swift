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

    init(session: ChatSession, style: ChatTextStyle) {
        self.session = session
        self.style = style
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(ChatRowCell.self, forCellWithReuseIdentifier: ChatRowCell.reuseID)
        collectionView.dataSource = self
        view.addSubview(collectionView)
        scroll = ChatScrollAuthority(collectionView: collectionView, layout: listLayout)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.frame = view.bounds
        let width = ChatLayoutMetrics.textWidth(containerWidth: view.bounds.width)
        guard width != table?.textWidth else { return }
        reload(textWidth: width)
    }

    /// 唯一的建表入口：宽度来自唯一口径，高度来自唯一权威。
    func reload(textWidth: CGFloat) {
        let sources = session.messages.map(RowSource.make(from:))
        let rows = RowProjection.rows(from: sources)
        let newTable = HeightAuthority.buildTable(rows: rows, textWidth: textWidth, style: style)
        table = newTable
        collectionView.reloadData()
        scroll?.commit(table: newTable, insets: currentInsets(), intent: .pinBottom)
    }

    /// inset 只是「意图的输入」，真正的写入由 ChatScrollAuthority 完成。
    private func currentInsets() -> ChatScrollAuthority.Insets {
        ChatScrollAuthority.Insets(top: view.safeAreaInsets.top + 8,
                                   bottom: view.safeAreaInsets.bottom + 8)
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
        return cell
    }
}
