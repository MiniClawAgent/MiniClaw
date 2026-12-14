import UIKit

/// 只负责画的 cell：接受「已算好的行 + 同一次排版的 layout」，不回报高度、不改布局。
final class ChatRowCell: UICollectionViewCell {
    static let reuseID = "ChatRowCell"

    private let canvas = ChatRowCanvas()
    private let selectionHost = ChatSelectionTextView()
    private var renderedRow: Row?
    private var renderedLayout: TextKitLayout?
    /// 点思考条展示本轮思考内容（由控制器统一呈现，不在 cell 里造界面）。
    var onThinkingTap: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(canvas)
        contentView.addSubview(selectionHost)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = contentView.bounds
        selectionHost.frame = selectionFrame(in: contentView.bounds)
    }

    func render(row: Row, layout: TextKitLayout?, style: ChatTextStyle) {
        renderedRow = row
        renderedLayout = layout
        canvas.onThinkingTap = onThinkingTap
        canvas.render(row: row, layout: layout, style: style)
        let selectable = row.kind == .assistantText || row.kind == .userText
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
    var onThinkingTap: ((String) -> Void)?
    private var thinkingText: String?
    private var thinkingRect: CGRect?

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
        self.thinkingText = nil
        self.thinkingRect = nil
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self),
              let rect = thinkingRect, rect.contains(point),
              let text = thinkingText else {
            super.touchesEnded(touches, with: event)
            return
        }
        onThinkingTap?(text)
    }

    override func draw(_ rect: CGRect) {
        guard let row, let style else { return }
        switch row.kind {
        case .userText:
            drawUserBubble(rect, style: style)
        case .assistantText:
            textLayout?.draw(in: rect)
        case .indicators(let indicators):
            drawIndicators(indicators, in: rect)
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

    /// 同一轮：思考条在最左，后面跟本轮工具圆点；工具超过 3 个折成 +N。
    private func drawIndicators(_ indicators: [Indicator], in rect: CGRect) {
        let size = ChatLayoutMetrics.indicatorSize
        let spacing = ChatLayoutMetrics.indicatorSpacing
        var x: CGFloat = 0
        for indicator in indicators {
            if case .thinking(_, let text) = indicator {
                drawThinkingBar(at: x, size: size, text: text)
                x += ChatLayoutMetrics.thinkingBarWidth + spacing
                break
            }
        }
        let tools = indicators.filter {
            if case .tool = $0 { return true }
            return false
        }
        let visible = min(tools.count, 3)
        for index in 0..<visible {
            drawDot(at: x, size: size, indicator: tools[index])
            x += size + spacing
        }
        let remaining = tools.count - visible
        if remaining > 0 {
            drawDot(at: x, size: size, indicator: nil, badge: "+\(remaining)")
        }
    }

    private func drawThinkingBar(at x: CGFloat, size: CGFloat, text: String) {
        let rect = CGRect(x: x, y: 0, width: ChatLayoutMetrics.thinkingBarWidth, height: size)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: size / 2)
        UIColor.secondarySystemFill.setFill()
        path.fill()
        (("✨ " + String(localized: "show_thinking_process")) as NSString).draw(
            in: rect.insetBy(dx: 12, dy: 0),
            withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                             .foregroundColor: UIColor.secondaryLabel,
                             .paragraphStyle: centeredParagraph()])
        thinkingRect = rect
        thinkingText = text
    }

    private func drawDot(at x: CGFloat, size: CGFloat, indicator: Indicator?, badge: String? = nil) {
        let dot = CGRect(x: x, y: 0, width: size, height: size)
        let path = UIBezierPath(ovalIn: dot)
        UIColor.secondarySystemBackground.setFill()
        path.fill()

        let color: UIColor
        let symbolName: String
        switch indicator {
        case .some(.thinking):
            color = .systemGreen
            symbolName = "wand.and.stars"
        case .some(.tool(let name, let success)):
            color = success ? .systemGreen : ChatLayoutMetrics.accentColor
            symbolName = symbol(for: name)
        case .none:
            color = .secondaryLabel
            symbolName = ""
        }
        color.setStroke()
        path.lineWidth = 1
        path.stroke()

        if let badge {
            (badge as NSString).draw(in: dot, withAttributes: [
                .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: UIColor.secondaryLabel,
                .paragraphStyle: centeredParagraph()
            ])
            return
        }
        guard !symbolName.isEmpty,
              let image = UIImage(systemName: symbolName,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)) else { return }
        image.withTintColor(color, renderingMode: .alwaysOriginal)
            .draw(in: dot.insetBy(dx: 10, dy: 10))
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

    private func symbol(for toolName: String) -> String {
        let name = toolName.lowercased()
        if name.contains("shell") || name.contains("terminal") { return "terminal" }
        if name.contains("browser") { return "globe" }
        if name.contains("image") || name.contains("vision") { return "photo" }
        if name.contains("memory") { return "brain.head.profile" }
        if name.contains("subagent") { return "person.2.fill" }
        if name.contains("write") || name.contains("edit") { return "square.and.pencil" }
        if name.contains("read") || name.contains("document") { return "doc.text" }
        return "wrench.and.screwdriver"
    }

    private func centeredParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        return paragraph
    }
}
