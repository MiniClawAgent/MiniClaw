import UIKit

/// 只负责画的 cell：接受「已算好的行 + 同一次排版的 layout」，不回报高度、不改布局。
final class ChatRowCell: UICollectionViewCell {
    static let reuseID = "ChatRowCell"

    private let canvas = ChatRowCanvas()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = contentView.bounds
    }

    func render(row: Row, layout: TextKitLayout?, style: ChatTextStyle) {
        canvas.render(row: row, layout: layout, style: style)
    }
}

/// 纯绘制视图：所有位置都来自 cell 的 bounds（即 RowTable 给的 frame），不参与尺寸决策。
private final class ChatRowCanvas: UIView {
    private var row: Row?
    private var textLayout: TextKitLayout?
    private var style: ChatTextStyle?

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
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let row, let style else { return }
        switch row.kind {
        case .userText:
            drawUserBubble(rect, style: style)
        case .assistantText:
            textLayout?.draw(in: rect)
        case .thinking:
            drawCapsule(rect, text: "✨ 思考过程", fill: .secondarySystemFill)
        case .tool(_, let success):
            drawToolDot(rect, success: success)
        }
    }

    private func drawUserBubble(_ rect: CGRect, style: ChatTextStyle) {
        let paddingH = ChatLayoutMetrics.bubblePaddingH
        let paddingV = ChatLayoutMetrics.bubblePaddingV
        let width = min(rect.width - 60, (textLayout?.usedWidth ?? 0) + 2 * paddingH)
        let bubble = CGRect(x: rect.width - width, y: 0, width: width, height: rect.height)
        let path = UIBezierPath(roundedRect: bubble, cornerRadius: ChatLayoutMetrics.bubbleCornerRadius)
        style.userBubbleColor.setFill()
        path.fill()
        textLayout?.draw(in: CGRect(x: bubble.minX + paddingH, y: paddingV,
                                    width: width - 2 * paddingH, height: rect.height - 2 * paddingV))
    }

    private func drawCapsule(_ rect: CGRect, text: String, fill: UIColor) {
        let capsule = CGRect(x: 0, y: 0, width: min(rect.width, 160), height: rect.height)
        let path = UIBezierPath(roundedRect: capsule, cornerRadius: capsule.height / 2)
        fill.setFill()
        path.fill()
        (text as NSString).draw(
            in: CGRect(x: 12, y: (capsule.height - 18) / 2, width: capsule.width - 24, height: 18),
            withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                             .foregroundColor: UIColor.secondaryLabel])
    }

    private func drawToolDot(_ rect: CGRect, success: Bool) {
        let side = ChatLayoutMetrics.toolRowHeight
        let dot = CGRect(x: 0, y: 0, width: side, height: side)
        let path = UIBezierPath(ovalIn: dot)
        UIColor.secondarySystemBackground.setFill()
        path.fill()
        (success ? UIColor.systemGreen : UIColor.systemOrange).setStroke()
        path.lineWidth = 1
        path.stroke()
        let symbol = UIImage(systemName: "wrench.and.screwdriver",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        symbol?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
            .draw(in: dot.insetBy(dx: 10, dy: 10))
    }
}
