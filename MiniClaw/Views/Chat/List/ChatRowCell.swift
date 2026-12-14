import UIKit

private enum CanvasHit {
    case thinking(String)
    case tools([ToolDetail])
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
        guard let hit = canvas.hit(at: tap.location(in: canvas)) else { return }
        switch hit {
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
    private var thinkingText: String?
    private var thinkingRect: CGRect?
    private var toolRects: [(CGRect, [ToolDetail])] = []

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
        self.toolRects = []
        setNeedsDisplay()
    }

    /// 命中区域在 draw 时记录，点击时只读，不重新计算布局。
    func hit(at point: CGPoint) -> CanvasHit? {
        if let rect = thinkingRect, rect.contains(point), let text = thinkingText {
            return .thinking(text)
        }
        for (rect, details) in toolRects where rect.contains(point) {
            return .tools(details)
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

    /// ✨ + 名字：旧 UI 的助理身份头（每行助手消息一行）。
    private func drawHeader(_ name: String, in rect: CGRect) {
        ("✨" as NSString).draw(in: CGRect(x: 0, y: 2, width: 22, height: 22),
                               withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        (name as NSString).draw(in: CGRect(x: 26, y: 3, width: rect.width - 26, height: 21),
                                withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                                                 .foregroundColor: UIColor.label])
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
        let tools = indicators.compactMap {
            if case .tool(let detail) = $0 { return detail }
            return nil
        }
        let visible = min(tools.count, 3)
        for index in 0..<visible {
            drawDot(at: x, size: size, indicator: .tool(tools[index]), badge: nil)
            x += size + spacing
        }
        let remaining = Array(tools.dropFirst(visible))
        if !remaining.isEmpty {
            drawDot(at: x, size: size, indicator: nil, badge: "+\(remaining.count)")
            // +N 圆点记录被折叠的全部工具，点开可逐条查看。
            if let last = toolRects.last {
                toolRects[toolRects.count - 1] = (last.0, remaining)
            }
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

    private func drawDot(at x: CGFloat, size: CGFloat, indicator: Indicator?, badge: String?) {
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
        case .some(.tool(let detail)):
            color = detail.success ? .systemGreen : ChatLayoutMetrics.accentColor
            symbolName = symbol(for: detail.name)
            toolRects.append((dot, [detail]))
        case .none:
            color = .secondaryLabel
            symbolName = ""
            toolRects.append((dot, []))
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
