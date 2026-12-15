import UIKit
import MiniClawKit

/// 块级 attachment 的**唯一视图工厂**：按 ChatBlockAttachment 的数据造视图。
/// 视图只读数据、不改表、不回报高度；frame 由 presenter 按 TextKit 的 boundingRect 给。
@MainActor
enum ChatAttachmentViews {
    static func make(_ attachment: ChatBlockAttachment) -> UIView {
        let view: UIView & ChatAttachmentUpdating
        switch attachment.content {
        case .code: view = ChatCodeBlockView()
        case .table: view = ChatTableBlockView()
        case .image: view = ChatImageBlockView()
        case .math: view = ChatMathBlockView()
        case .rule: view = ChatRuleBlockView()
        }
        view.update(attachment)
        return view
    }

    static func update(_ view: UIView, with attachment: ChatBlockAttachment) {
        (view as? ChatAttachmentUpdating)?.update(attachment)
    }
}

@MainActor
protocol ChatAttachmentUpdating: AnyObject {
    func update(_ attachment: ChatBlockAttachment)
}

// MARK: - 分隔线

private final class ChatRuleBlockView: UIView, ChatAttachmentUpdating {
    private let line = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        line.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.3)
        addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ attachment: ChatBlockAttachment) {}

    override func layoutSubviews() {
        super.layoutSubviews()
        line.frame = CGRect(x: 0, y: (bounds.height - 1) / 2, width: bounds.width, height: 1)
    }
}

// MARK: - 代码块卡片

private final class ChatCodeBlockView: UIView, ChatAttachmentUpdating {
    private let langLabel = UILabel()
    private let scrollView = UIScrollView()
    private let codeView = UITextView()
    private let copyButton = UIButton(type: .system)
    private let headerDivider = UIView()
    private var currentKey = ""
    private var code = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = ChatAttachmentMetrics.codeCornerRadius
        clipsToBounds = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        codeView.isEditable = false
        codeView.isSelectable = true
        codeView.isScrollEnabled = false
        codeView.backgroundColor = .clear
        codeView.textContainerInset = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        codeView.textContainer.lineFragmentPadding = 0
        codeView.textContainer.lineBreakMode = .byClipping
        scrollView.addSubview(codeView)
        addSubview(scrollView)
        addSubview(langLabel)
        addSubview(headerDivider)
        copyButton.addTarget(self, action: #selector(copyCode), for: .touchUpInside)
        addSubview(copyButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ attachment: ChatBlockAttachment) {
        guard case .code(let code, let language, _) = attachment.content else { return }
        guard attachment.key != currentKey else { return }
        currentKey = attachment.key
        self.code = code
        let style = attachment.style
        backgroundColor = style.codeBackground
        langLabel.font = .systemFont(ofSize: 11, weight: .medium)
        langLabel.textColor = .white.withAlphaComponent(0.4)
        headerDivider.backgroundColor = .white.withAlphaComponent(0.12)
        langLabel.text = (language ?? "text").lowercased()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = ChatAttachmentMetrics.codeLineSpacing
        paragraph.lineBreakMode = .byClipping
        codeView.attributedText = NSAttributedString(string: code, attributes: [
            .font: ChatAttachmentMetrics.codeFont(style),
            .foregroundColor: style.codePlainColor,
            .paragraphStyle: paragraph
        ])
        let config = UIImage.SymbolConfiguration(pointSize: 9, weight: .medium)
        copyButton.setImage(UIImage(systemName: "doc.on.doc", withConfiguration: config), for: .normal)
        copyButton.tintColor = .white.withAlphaComponent(0.5)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width, height = bounds.height
        let header = ChatAttachmentMetrics.codeHeaderHeight
        // 语言标签与复制按钮的中线都对齐到头部行中线（复制的 44pt 命中区会上下溢出，
        // 只把它当作有效点击范围，图标本身随中线走）。
        langLabel.frame = CGRect(x: 12, y: 0, width: max(0, width - 60), height: header)
        let copySize = ChatAttachmentMetrics.codeCopyButtonSize
        copyButton.frame = CGRect(x: width - copySize, y: (header - copySize) / 2,
                                  width: copySize, height: copySize)
        headerDivider.frame = CGRect(x: 0, y: header, width: width,
                                     height: ChatAttachmentMetrics.codeHeaderDividerHeight)
        let top = ChatAttachmentMetrics.codeTopWithLanguage
        // 与参考一致：滚动视图铺到卡片底边，底部留白计入 contentSize，
        // 这样横向滚动条贴底，而不是悬在底部留白上面。
        scrollView.frame = CGRect(x: 0, y: top, width: width, height: max(0, height - top))
        let fitting = codeView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                   height: CGFloat.greatestFiniteMagnitude))
        codeView.frame = CGRect(x: 0, y: 0, width: max(scrollView.bounds.width, fitting.width),
                                height: fitting.height)
        scrollView.contentSize = CGSize(width: codeView.frame.width,
                                        height: codeView.frame.height
                                            + ChatAttachmentMetrics.codeBottomPadding)
    }

    @objc private func copyCode() {
        UIPasteboard.general.string = code
        let config = UIImage.SymbolConfiguration(pointSize: 9, weight: .medium)
        copyButton.setImage(UIImage(systemName: "checkmark", withConfiguration: config), for: .normal)
        copyButton.tintColor = .systemGreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.copyButton.setImage(UIImage(systemName: "doc.on.doc", withConfiguration: config), for: .normal)
            self.copyButton.tintColor = .white.withAlphaComponent(0.5)
        }
    }
}

// MARK: - 表格卡片

private final class ChatTableBlockView: UIView, ChatAttachmentUpdating, UIContextMenuInteractionDelegate {
    private let scrollView = UIScrollView()
    private var currentKey = ""
    private var rows: [[NSAttributedString]] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = ChatAttachmentMetrics.tableCornerRadius
        layer.borderWidth = 0.5
        clipsToBounds = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = false
        addSubview(scrollView)
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = UIColor.label.withAlphaComponent(0.25)
            .resolvedColor(with: traitCollection).cgColor
    }

    func update(_ attachment: ChatBlockAttachment) {
        guard case .table(let rows, _, _) = attachment.content else { return }
        guard attachment.key != currentKey else { return }
        currentKey = attachment.key
        self.rows = rows
        layer.borderColor = UIColor.label.withAlphaComponent(0.25)
            .resolvedColor(with: traitCollection).cgColor
        scrollView.subviews.forEach { $0.removeFromSuperview() }
        let layout = ChatAttachmentMetrics.tableLayout(rows: rows, style: attachment.style,
                                                       maxWidth: attachment.maxWidth)
        var y: CGFloat = 0
        for (rowIndex, row) in rows.enumerated() {
            let rowHeight = rowIndex < layout.heights.count ? layout.heights[rowIndex] : ChatAttachmentMetrics.tableMinRowHeight
            var x: CGFloat = 0
            for (column, cell) in row.enumerated() {
                let width = column < layout.widths.count ? layout.widths[column] : 80
                let labelWidth = max(0, width - ChatAttachmentMetrics.tableCellPaddingH * 2)
                let label = UILabel()
                label.numberOfLines = 0
                label.attributedText = cell
                let textHeight = ceil(label.sizeThatFits(
                    CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height)
                label.frame = CGRect(x: x + ChatAttachmentMetrics.tableCellPaddingH,
                                     y: y + (rowHeight - textHeight) / 2,
                                     width: labelWidth, height: textHeight)
                scrollView.addSubview(label)
                if column > 0 {
                    scrollView.addSubview(separator(CGRect(x: x - 0.25, y: y, width: 0.5, height: rowHeight)))
                }
                x += width
            }
            y += rowHeight
            if rowIndex < rows.count - 1 {
                scrollView.addSubview(separator(CGRect(x: 0, y: y - 0.25, width: layout.total, height: 0.5)))
            }
        }
        scrollView.contentSize = CGSize(width: layout.total, height: y)
        setNeedsLayout()
    }

    private func separator(_ frame: CGRect) -> UIView {
        let view = UIView(frame: frame)
        view.backgroundColor = UIColor.label.withAlphaComponent(0.25)
        return view
    }

    /// 长按复制整表（制表符分隔纯文本），与参考的 Copy Table 一致。
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [UIAction(title: String(localized: "Copy Table")) { _ in
                UIPasteboard.general.string = self?.rows
                    .map { $0.map(\.string).joined(separator: "\t") }
                    .joined(separator: "\n")
            }])
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
    }
}

// MARK: - 图片 / 公式

private final class ChatImageBlockView: UIView, ChatAttachmentUpdating {
    private let imageView = UIImageView()
    private let caption = UILabel()
    private var currentKey = ""
    private var source = ""
    private var sourceURL: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .secondaryLabel
        caption.textAlignment = .center
        caption.numberOfLines = 2
        addSubview(imageView)
        addSubview(caption)
        let tap = UITapGestureRecognizer(target: self, action: #selector(openSource))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ attachment: ChatBlockAttachment) {
        guard case .image(let source, let alt, _) = attachment.content else { return }
        guard attachment.key != currentKey else { return }
        currentKey = attachment.key
        self.source = source
        caption.text = alt.isEmpty ? source : alt
        guard ChatAttachmentMetrics.isImageSource(source) else {
            imageView.image = nil
            sourceURL = nil
            caption.text = "📎 " + (alt.isEmpty ? (source as NSString).lastPathComponent : alt)
            backgroundColor = .secondarySystemBackground
            layer.cornerRadius = 8
            setNeedsLayout()
            return
        }
        backgroundColor = .clear
        layer.cornerRadius = 0
        // miniclaw://workspace/… 必须按当前会话解析成磁盘文件（不能只认 http/file）。
        let url = ChatImageLoader.url(for: source, sessionID: attachment.sessionID)
        sourceURL = url
        if alt.isEmpty { caption.text = url?.lastPathComponent ?? source }
        imageView.image = url.flatMap { ChatImageLoader.cached($0) }
        let key = currentKey
        if let url {
            ChatImageLoader.load(url) { [weak self] image in
                guard let self, self.currentKey == key else { return }
                self.imageView.image = image
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.height <= ChatAttachmentMetrics.fileCardHeight + 4 {
            imageView.isHidden = true
            caption.frame = CGRect(x: 10, y: 0, width: max(0, bounds.width - 20), height: bounds.height)
        } else {
            imageView.isHidden = false
            imageView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 24))
            caption.frame = CGRect(x: 8, y: bounds.height - 24, width: max(0, bounds.width - 16), height: 20)
        }
    }

    @objc private func openSource() {
        guard let url = sourceURL, let scheme = url.scheme,
              scheme == "http" || scheme == "https" else { return }
        UIApplication.shared.open(url)
    }
}

private final class ChatMathBlockView: UIView, ChatAttachmentUpdating {
    private let imageView = UIImageView()
    private var currentKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        backgroundColor = .clear
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ attachment: ChatBlockAttachment) {
        guard case .math(let latex, let display) = attachment.content else { return }
        guard attachment.key != currentKey else { return }
        currentKey = attachment.key
        let fontSize = attachment.style.bodyFont.pointSize
        let result = SwiftMathRenderer.render(latex: latex, displayMode: display, fontSize: fontSize)
            ?? SwiftMathRenderer.renderFallback(latex: latex, displayMode: display, fontSize: fontSize)
        imageView.image = result?.image
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
    }
}
