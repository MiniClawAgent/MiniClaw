import UIKit

extension Notification.Name {
    /// 「添加到输入框」的唯一通知名（发送与接收共用，禁止再写字面量）。
    static let chatInputAppendRequested = Notification.Name("chatInputAppendRequested")
    /// [S163] 长按「复制截图」成功并写好剪贴板：ChatView 弹一条可去粘贴的轻提示。
    static let chatScreenshotCopied = Notification.Name("MiniClaw.chatScreenshotCopied")
}

/// 只承接系统选中交互的透明宿主：文字由 `ChatRowCanvas` 用同一次排版绘制，
/// 本视图把前景设为透明，不画字、不回报高度、不改布局。
final class ChatSelectionTextView: UITextView, UITextViewDelegate {
    /// [S154] 长按菜单：由 ChatRowCell 按当前行 messageID 提供消息级动作。
    var menuProvider: (() -> UIMenu?)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        tintColor = ChatLayoutMetrics.accentColor
        // 链接文字只由 ChatRowCanvas 画一次；宿主不得用系统 linkTextAttributes 再画，
        // 否则两套排版对长 URL 换行点不同会叠字。保留 .link 属性只为了 UITextViewDelegate
        // 能收到点击（S118），linkTextAttributes 设为 clear/无下划线保证不再画一遍。
        linkTextAttributes = [.foregroundColor: UIColor.clear, .underlineStyle: 0]
        textContainerInset = UIEdgeInsets(top: ChatLayoutMetrics.textVerticalInset,
                                          left: 0, bottom: ChatLayoutMetrics.textVerticalInset, right: 0)
        // [S137] 这里以前写 `if let container = textContainer`，拿到的是本 init 的入参（nil），
        // 不是 self.textContainer → lineFragmentPadding 从未设为 0，UITextView 默认 5pt 内边距
        // 让选区整体右偏、每行少 10pt 换行早，选区自然对不上绘制的字。必须改 self 的容器。
        let container = self.textContainer
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.allowsNonContiguousLayout = false
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 用同一份 attributedString，仅把前景改透明，避免画两遍字。
    /// [S137] containerWidth 必须与 TextKitLayout 排版时的容器宽一致：附件透明占位的
    /// attachmentBounds 会按 proposedLineFragment.width 算尺寸，不能拿 install 当下的旧
    /// bounds（首次为 0 / 复用为上一行宽度），否则块级内容后面的行列也对不齐。
    func install(attributed: NSAttributedString, containerWidth: CGFloat) {
        let copy = NSMutableAttributedString(attributedString: attributed)
        let range = NSRange(location: 0, length: copy.length)
        copy.addAttribute(.foregroundColor, value: UIColor.clear, range: range)
        copy.removeAttribute(.backgroundColor, range: range)
        // [S118] 不能去掉 .link：去掉后 UITextView 不会识别链接，delegate 永远收不到点击。
        // 前面整段 foregroundColor 已置 clear，配上空 linkTextAttributes 不会重画文字。
        // 图片/公式 attachment 不受前景色影响：换成同尺寸的透明附件，
        // 保持排版与命中区域一致，但不会把图再画一遍。
        copy.enumerateAttribute(.attachment, in: range, options: []) { value, r, _ in
            guard let original = value as? NSTextAttachment else { return }
            let blank = NSTextAttachment()
            blank.image = Self.transparentImage
            // ChatBlockAttachment 的尺寸来自 attachmentBounds 重写（bounds 恒零），
            // 必须按同一口径取真实占位，否则选中宿主按 1×1 排版，命中区域全错。
            if let block = original as? ChatBlockAttachment {
                blank.bounds = block.attachmentBounds(
                    for: nil,
                    proposedLineFragment: CGRect(x: 0, y: 0, width: containerWidth, height: 0),
                    glyphPosition: .zero, characterIndex: 0)
            } else {
                blank.bounds = original.bounds
            }
            copy.addAttribute(.attachment, value: blank, range: r)
        }
        attributedText = copy
    }

    private static let transparentImage: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }()

    private var selectedText: String? {
        guard let range = selectedTextRange, !range.isEmpty else { return nil }
        return text(in: range)
    }

    /// 系统选中菜单里补一项「添加到输入框」（iOS 16+ 的 UITextViewDelegate 官方口子）。
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        let append = UIAction(title: String(localized: "Add to Chat Input"),
                               image: UIImage(systemName: "plus.bubble")) { [weak self] _ in
            guard let text = self?.selectedText, !text.isEmpty else { return }
            NotificationCenter.default.post(name: .chatInputAppendRequested, object: nil,
                                            userInfo: ["text": text])
        }
        // [S154] 在不破坏系统 Copy/Lookup 与既有「添加到输入框」的前提下，并入消息级长按动作。
        var children = suggestedActions + [append]
        if let extra = menuProvider?()?.children { children.append(contentsOf: extra) }
        return UIMenu(children: children)
    }

    /// [S118] 聊天消息的链接点击：通用设置「在内置浏览器中打开链接」。
    /// 开 → 发 .miniClawOpenURLRequested（ChatView 收下并带 startURL 弹 BrowserView）；
    /// 关 → 交给系统用 Safari 打开。此前这个 delegate 恒 false，.link 又被删掉，
    /// 设置页的开关完全没有消费端。
    func textView(_ textView: UITextView, shouldInteractWith URL: URL,
                  in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        guard interaction == .invokeDefaultAction else { return false }
        let scheme = URL.scheme?.lowercased() ?? ""
        if scheme == "miniclaw" {
            // [S153] 交给 ChatView 用当前 sessionID 解析成会话文件 URL 后进统一预览；
            // 非文件型 miniclaw 深链由 ChatView 回落 UIApplication.open。
            NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: URL)
        } else if (scheme == "http" || scheme == "https"), MiniClawOpenURLHandler.openLinksInline() {
            NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: URL)
        } else {
            UIApplication.shared.open(URL)
        }
        return false
    }
}
