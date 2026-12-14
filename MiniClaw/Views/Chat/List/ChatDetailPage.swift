import UIKit

extension IndicatorBadge.Tone {
    /// 指示器与详情卡片共用的唯一颜色口径。
    var uiColor: UIColor {
        switch self {
        case .success: return .systemGreen
        case .running: return ChatLayoutMetrics.accentColor
        case .interrupted: return .systemOrange
        case .neutral: return .secondaryLabel
        }
    }
}

/// 详情卡片里的一节（标题 + 可选中正文）。
struct ChatDetailSection {
    let title: String
    let body: String
    let monospaced: Bool
}

/// 一张详情弹卡的全部内容；思考与工具都用它，改这里两类弹卡一起变。
struct ChatDetailPageContent {
    let title: String
    let symbol: String
    let subtitle: String
    let tone: IndicatorBadge.Tone
    let sections: [ChatDetailSection]
}

/// 弹卡顶部：图标 + 标题 + 副标题（状态/摘要/字数）。
final class ChatDetailHeaderView: UIView {
    init(content: ChatDetailPageContent) {
        super.init(frame: .zero)
        let icon = UIImageView(image: UIImage(systemName: content.symbol,
                                              withConfiguration: UIImage.SymbolConfiguration(
                                                pointSize: 20, weight: .semibold)))
        icon.tintColor = content.tone.uiColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32)
        ])

        let title = UILabel()
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.text = content.title
        let subtitle = UILabel()
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabel
        subtitle.text = content.subtitle
        subtitle.numberOfLines = 2
        let labels = UIStackView(arrangedSubviews: [title, subtitle])
        labels.axis = .vertical
        labels.spacing = 3

        let stack = UIStackView(arrangedSubviews: [icon, labels])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 一节卡片：标题、复制按钮、可选中正文（等宽/正文两档）。
final class ChatDetailCardView: UIView {
    private let body: String

    init(section: ChatDetailSection) {
        self.body = section.body
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous

        let title = UILabel()
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.text = section.title
        let copy = UIButton(type: .system)
        copy.setTitle(String(localized: "copy_action"), for: .normal)
        copy.titleLabel?.font = .systemFont(ofSize: 12)
        copy.addTarget(self, action: #selector(copyBody), for: .touchUpInside)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [title, copy])
        header.axis = .horizontal
        header.alignment = .center

        let bodyView = UITextView()
        bodyView.isEditable = false
        bodyView.isSelectable = true
        bodyView.isScrollEnabled = false
        bodyView.backgroundColor = .clear
        bodyView.textContainerInset = .zero
        bodyView.textContainer.lineFragmentPadding = 0
        bodyView.font = section.monospaced
            ? .monospacedSystemFont(ofSize: 12, weight: .regular)
            : .systemFont(ofSize: 14)
        bodyView.textColor = .label
        bodyView.text = section.body

        let stack = UIStackView(arrangedSubviews: [header, bodyView])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func copyBody() {
        UIPasteboard.general.string = body
    }
}
