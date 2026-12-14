import UIKit

private enum CanvasHit {
    case badge(IndicatorContent)
}

/// 只负责画的 cell：接受「已算好的行 + 同一次排版的 layout」，不回报高度、不改布局。
/// 指示器的点击由 contentView 上唯一的手势识别器承接，命中区域由 Canvas 绘制时记录。
final class ChatRowCell: UICollectionViewCell {
    static let reuseID = "ChatRowCell"

    private let canvas = ChatRowCanvas()
    private let selectionHost = ChatSelectionTextView()
    private let tap = UITapGestureRecognizer()
    private var renderedRow: Row?
    private var renderedLayout: TextKitLayout?

    var onThinkingTap: ((String) -> Void)?
    var onToolTap: (([ToolDetail]) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(canvas)
        contentView.addSubview(selectionHost)
        tap.addTarget(self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        contentView.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = contentView.bounds
        selectionHost.frame = selectionFrame(in: contentView.bounds)
    }

    @objc private func handleTap() {
        guard case .badge(let content)? = canvas.hit(at: tap.location(in: canvas)) else { return }
        switch content {
        case .thinking(let text): onThinkingTap?(text)
        case .tools(let details): onToolTap?(details)
        }
    }

    func render(row: Row, layout: TextKitLayout?, style: ChatTextStyle) {
        renderedRow = row
        renderedLayout = layout
        canvas.render(row: row, layout: layout, style: style)
        let selectable = row.kind == .assistantText || row.kind == .userText
        tap.isEnabled = !selectable
        selectionHost.isHidden = !selectable
        if selectable, let attributed = layout?.attributedString {
            selectionHost.install(attributed: attributed)
        }
        setNeedsLayout()
    }

    /// 选中宿主的框与「绘制文字的起点」完全对齐（同一份常量，不另算一套）。
    private func selectionFrame(in bounds: CGRect) -> CGRect {
        guard let row = renderedRow else { return .zero }
        switch row.kind {
        case .assistantText:
            return bounds
        case .userText:
            let paddingH = ChatLayoutMetrics.bubblePaddingH
            let paddingV = ChatLayoutMetrics.bubblePaddingV
            let width = min(bounds.width - ChatLayoutMetrics.bubbleLeadingSpacer,
                            (renderedLayout?.usedWidth ?? 0) + 2 * paddingH)
            return CGRect(x: bounds.width - width + paddingH, y: paddingV,
                          width: width - 2 * paddingH, height: bounds.height - paddingV)
        default:
            return .zero
        }
    }
}

/// 纯绘制视图：所有位置都来自 cell 的 bounds（即 RowTable 给的 frame），不参与尺寸决策。
private final class ChatRowCanvas: UIView {
    private var row: Row?
    private var textLayout: TextKitLayout?
    private var style: ChatTextStyle?
    /// 唯一的命中登记表：不区分思考/工具，内容由 IndicatorContent 携带。
    private var badgeRects: [(CGRect, IndicatorContent)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render(row: Row, layout: TextKitLayout?, style: ChatTextStyle) {
        self.row = row
        self.textLayout = layout
        self.style = style
        self.badgeRects = []
        setNeedsDisplay()
    }

    /// 命中区域在 draw 时记录，点击时只读，不重新计算布局。
    func hit(at point: CGPoint) -> CanvasHit? {
        for (rect, content) in badgeRects where rect.contains(point) {
            return .badge(content)
        }
        return nil
    }

    override func draw(_ rect: CGRect) {
        guard let row, let style else { return }
        switch row.kind {
        case .userText:
            drawUserBubble(rect, style: style)
        case .header(let name):
            drawHeader(name, in: rect)
        case .assistantText:
            textLayout?.draw(in: rect)
        case .indicators(let indicators):
            drawIndicators(indicators)
        case .status(let status):
            drawStatus(status, in: rect)
        }
    }

    private func drawUserBubble(_ rect: CGRect, style: ChatTextStyle) {
        let paddingH = ChatLayoutMetrics.bubblePaddingH
        let paddingV = ChatLayoutMetrics.bubblePaddingV
        let width = min(rect.width - ChatLayoutMetrics.bubbleLeadingSpacer,
                        (textLayout?.usedWidth ?? 0) + 2 * paddingH)
        let bubble = CGRect(x: rect.width - width, y: 0, width: width, height: rect.height)
        let path = UIBezierPath(roundedRect: bubble, cornerRadius: ChatLayoutMetrics.bubbleCornerRadius)
        style.userBubbleColor.setFill()
        path.fill()
        textLayout?.draw(in: CGRect(x: bubble.minX + paddingH, y: paddingV,
                                    width: width - 2 * paddingH, height: rect.height - 2 * paddingV))
    }

    /// ✨ + 名字：旧 UI 的助理身份头（每条助手消息一行）。
    private func drawHeader(_ name: String, in rect: CGRect) {
        ("✨" as NSString).draw(in: CGRect(x: 0, y: 2, width: 22, height: 22),
                               withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        (name as NSString).draw(in: CGRect(x: 26, y: 3, width: rect.width - 26, height: 21),
                                withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                                                 .foregroundColor: UIColor.label])
    }

    /// 本轮全部指示器统一经 IndicatorPresentation 转成同一种 badge，再逐个用 drawBadge 画。
    private func drawIndicators(_ indicators: [Indicator]) {
        let badges = indicators.map(IndicatorPresentation.badge(for:))
        let visible = Array(badges.prefix(ChatLayoutMetrics.indicatorMaxVisible))
        let remaining = Array(badges.dropFirst(ChatLayoutMetrics.indicatorMaxVisible))
        var x: CGFloat = 0
        for badge in visible {
            x += drawBadge(badge, at: x) + ChatLayoutMetrics.indicatorSpacing
        }
        if !remaining.isEmpty {
            let details = remaining.flatMap { badge -> [ToolDetail] in
                if case .tools(let items) = badge.content { return items }
                return []
            }
            _ = drawBadge(IndicatorPresentation.overflow(details), at: x)
        }
    }

    /// **所有指示器共用的唯一绘制函数**：改这里，思考/工具/+N 一起变。
    private func drawBadge(_ badge: IndicatorBadge, at x: CGFloat) -> CGFloat {
        let size = ChatLayoutMetrics.indicatorSize
        let width = ChatLayoutMetrics.indicatorBadgeWidth
        let frame = CGRect(x: x, y: 0, width: width, height: size)
        let path = UIBezierPath(roundedRect: frame, cornerRadius: size / 2)
        UIColor.secondarySystemBackground.setFill()
        path.fill()
        let color = tint(for: badge.tone)
        color.setStroke()
        path.lineWidth = 1
        path.stroke()

        let symbolSide = ChatLayoutMetrics.indicatorSymbolSize + 2
        if let image = UIImage(systemName: badge.symbol,
                               withConfiguration: UIImage.SymbolConfiguration(
                                pointSize: ChatLayoutMetrics.indicatorSymbolSize, weight: .semibold)) {
            image.withTintColor(color, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: x + 8, y: (size - symbolSide) / 2,
                                 width: symbolSide, height: symbolSide))
        }
        let labelX = x + 8 + symbolSide + 4
        (badge.label as NSString).draw(
            in: CGRect(x: labelX, y: (size - 16) / 2, width: frame.maxX - labelX - 8, height: 16),
            withAttributes: [.font: UIFont.systemFont(ofSize: ChatLayoutMetrics.indicatorLabelSize,
                                                      weight: .semibold),
                             .foregroundColor: UIColor.secondaryLabel,
                             .paragraphStyle: truncatingParagraph()])
        badgeRects.append((frame, badge.content))
        return width
    }

    private func tint(for tone: IndicatorBadge.Tone) -> UIColor {
        switch tone {
        case .success: return .systemGreen
        case .running: return ChatLayoutMetrics.accentColor
        case .interrupted: return .systemOrange
        case .neutral: return .secondaryLabel
        }
    }

    private func drawStatus(_ status: RowStatus, in rect: CGRect) {
        let symbolName: String
        let text: String
        let color: UIColor
        switch status.state {
        case .responding:
            symbolName = "arrow.triangle.2.circlepath"
            text = String(localized: "replying")
            color = .systemGreen
        case .paused:
            symbolName = "pause.circle.fill"
            text = String(localized: "paused")
            color = .systemOrange
        case .completed:
            symbolName = "checkmark.circle.fill"
            text = String(localized: "completed")
            color = .systemGreen
        case .stopped:
            symbolName = "stop.circle.fill"
            text = String(localized: "stopped")
            color = .systemOrange
        case .interrupted:
            symbolName = "exclamationmark.triangle.fill"
            text = String(localized: "interrupted")
            color = .systemRed
        case .error(let message, _):
            symbolName = "exclamationmark.triangle.fill"
            text = String(message.prefix(60))
            color = .systemRed
        }

        if let image = UIImage(systemName: symbolName,
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) {
            image.withTintColor(color, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 0, y: (rect.height - 14) / 2, width: 14, height: 14))
        }
        var line = text
        if let elapsed = status.elapsed, elapsed >= 1 { line += " · \(Int(elapsed.rounded()))s" }
        if let speed = status.speed, speed > 0 { line += " · \(Int(speed.rounded()))tok/s" }
        (line as NSString).draw(in: CGRect(x: 19, y: (rect.height - 16) / 2,
                                           width: rect.width - 19, height: 16),
                                withAttributes: [.font: UIFont.systemFont(ofSize: 12),
                                                 .foregroundColor: UIColor.secondaryLabel])
    }

    private func truncatingParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return paragraph
    }
}
