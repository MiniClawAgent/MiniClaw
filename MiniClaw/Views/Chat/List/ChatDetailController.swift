import UIKit

/// 通用详情页：标题 + 若干「小节标题/正文」，只读可选中。
/// 思考内容与工具参数/结果共用这一处呈现，不各自造界面。
final class ChatDetailController: UIViewController {
    struct Section {
        let title: String
        let body: String
    }

    private let pageTitle: String
    private let sections: [Section]

    init(title: String, sections: [Section]) {
        self.pageTitle = title
        self.sections = sections
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = pageTitle
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done,
                                                            target: self, action: #selector(close))

        let text = NSMutableAttributedString()
        for section in sections {
            if !section.title.isEmpty {
                text.append(NSAttributedString(string: section.title + "\n",
                                               attributes: [.font: UIFont.boldSystemFont(ofSize: 14),
                                                             .foregroundColor: UIColor.label]))
            }
            text.append(NSAttributedString(string: section.body + "\n\n",
                                           attributes: [.font: UIFont.systemFont(ofSize: 13),
                                                         .foregroundColor: UIColor.secondaryLabel]))
        }

        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.attributedText = text
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
