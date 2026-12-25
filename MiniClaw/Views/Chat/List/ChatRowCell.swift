import UIKit
import SwiftUI
import AVFoundation
import Combine

private enum CanvasHit {
    case badge(IndicatorContent, UUID?)
}

/// 只负责画的 cell：接受「已算好的行 + 同一次排版的 layout」，不回报高度、不改布局。
/// [S146] 指示器点击由 ChatListController 挂在 collectionView 上的持久 tap 承接
/// （cell 的 contentView 手势会在流式 reloadData 时被重配/打断）；这里只提供命中查询。
final class ChatRowCell: UICollectionViewCell {
    static let reuseID = "ChatRowCell"

    /// [S154] 按 messageID 构造长按菜单（ChatListController 注入）。
    var menuProvider: ((UUID) -> UIMenu?)?

    private let canvas = ChatRowCanvas()
    private let selectionHost = ChatSelectionTextView()
    // [S136] 整层 host 会盖在 selectionHost 上吞掉所有触摸（S40 起的选择宿主角落被挡住）。
    // 只有实际命中附件子视图才返回 hit，其余区域返回 nil 穿透给下层文字选择宿主。
    private let attachmentHost = ChatAttachmentHostView()
    private let attachmentPresenter = ChatAttachmentPresenter()
    private let respondingRing = ChatRespondingRing()
    /// [S180] 纯音频用户消息的播放卡片。S182 改为纯 UIKit 控件：
    /// cell 里的 UIHostingController 会继承 contentView 波动的 safeArea.top（实测 0→122→0），
    /// 把 48pt 固定音频行挤得上下错位；UIKit 卡片用绝对 frame，不受 safe area 影响。
    /// 播放状态仍在 VoiceAudioMessagePlayer 单例里，所以流式 reloadData / cell 复用不打断。
    private let audioControl = ChatVoiceAudioMessageControl()
    /// 会话 host 目录；ChatListController 在 render 前注入，用来解析 attachments/<name>。
    var audioBaseDirectory: URL?
    private var renderedRow: Row?
    private var renderedLayout: TextKitLayout?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(canvas)
        contentView.addSubview(selectionHost)
        contentView.addSubview(respondingRing)
        // 附件视图在最上层：可点可滚，其余区域仍由透明选择宿主承接。
        contentView.addSubview(attachmentHost)
        audioControl.backgroundColor = .clear
        audioControl.isHidden = true
        contentView.addSubview(audioControl)
        // [S154] 无文字宿主的行（思考/工具指示器、状态行）由 canvas 承接长按菜单；
        // 文字行被上层透明 ChatSelectionTextView 覆盖，走其 editMenuForTextIn 扩展。
        canvas.addInteraction(UIContextMenuInteraction(delegate: self))
        selectionHost.menuProvider = { [weak self] in
            guard let self, let row = self.renderedRow else { return nil }
            return self.menuProvider?(row.messageID)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = contentView.bounds
        selectionHost.frame = selectionFrame(in: contentView.bounds)
        attachmentHost.frame = contentView.bounds
        audioControl.frame = contentView.bounds
        // 复用换高后按新 bounds 重摆一次附件视图，避免沿用旧 rect。
        attachmentPresenter.sync(host: attachmentHost, layout: renderedLayout,
                                 rect: contentView.bounds)
        updateRespondingRing()
    }

    /// [S146] 给挂在外层 collectionView 的持久 tap 做命中查询（point 为传入 view 坐标系）。
    func indicatorHit(at point: CGPoint, in view: UIView) -> (content: IndicatorContent, anchorToolID: UUID?)? {
        guard case .badge(let content, let anchorToolID)? =
            canvas.hit(at: canvas.convert(point, from: view)) else { return nil }
        return (content, anchorToolID)
    }

    func render(row: Row, layout: TextKitLayout?, style: ChatTextStyle) {
        renderedRow = row
        renderedLayout = layout
        canvas.render(row: row, layout: layout, style: style)
        updateRespondingRing()
        let selectable = row.kind == .assistantText || row.kind == .userText
        selectionHost.isHidden = !selectable
        if selectable, let attributed = layout?.attributedString {
            selectionHost.install(attributed: attributed, containerWidth: layout?.containerWidth ?? bounds.width)
        }
        attachmentPresenter.sync(host: attachmentHost, layout: layout, rect: contentView.bounds)
        // [S180/S182] 纯音频用户消息：替换 canvas 的附件 chip 行为独立音频卡片。
        if case .audioMessage(let paths) = row.kind, let base = audioBaseDirectory {
            audioControl.configure(urls: paths.map { base.appendingPathComponent($0) },
                                   title: String(localized: "voice_message"),
                                   bubbleColor: style.userBubbleColor)
            audioControl.isHidden = false
        } else {
            audioControl.isHidden = true
            audioControl.clear()
        }
        setNeedsLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        attachmentPresenter.clear()
        audioControl.isHidden = true
        audioControl.clear()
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

    /// 旋转环只在回复中状态行出现；位置与 drawStatus 的图标框同规则。
    private func updateRespondingRing() {
        let responding: Bool
        if case .status(let status)? = renderedRow?.kind,
           case .responding = status.state { responding = true } else { responding = false }
        respondingRing.isHidden = !responding
        guard responding else {
            respondingRing.stop()
            return
        }
        let side: CGFloat = 14
        respondingRing.frame = CGRect(x: 0, y: (contentView.bounds.height - side) / 2,
                                      width: side, height: side)
        respondingRing.start()
    }
}

extension ChatRowCell: UIContextMenuInteractionDelegate {
    /// [S154] 指示器/状态等非文字行的长按菜单（消息级动作）。
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let row = renderedRow, let menu = menuProvider?(row.messageID),
              !menu.children.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}

/// 纯绘制视图：所有位置都来自 cell 的 bounds（即 RowTable 给的 frame），不参与尺寸决策。
private final class ChatRowCanvas: UIView {
    private var row: Row?
    private var textLayout: TextKitLayout?
    private var style: ChatTextStyle?
    /// 唯一的命中登记表：不区分思考/工具，内容由 IndicatorContent 携带。
    private var badgeRects: [(CGRect, IndicatorContent, UUID?)] = []
    /// [S145] 同一份徽标布局供 draw 与 hit 共用；不能等 draw 时才登记 hitRect。
    private struct BadgeSlot {
        let badge: IndicatorBadge
        let x: CGFloat
        let width: CGFloat
    }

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
        // [S145] 在 render 当场算好 hitRect，不让它等下一次 draw 才登记。
        // 流式每次 reloadData 都会 render→(setNeedsDisplay)；旧实现先清空 badgeRects，
        // 若用户恰在这段空窗点指示器，hit(at:) 返回 nil → 「有时点了不弹」。
        if case .indicators(let indicators) = row.kind {
            badgeRects = badgeSlots(for: indicators).map { slot in
                (CGRect(x: slot.x, y: 0, width: slot.width,
                        height: ChatLayoutMetrics.indicatorSize),
                 slot.badge.content, slot.badge.anchorToolID)
            }
        } else {
            badgeRects = []
        }
        setNeedsDisplay()
    }

    /// 命中区域在 draw 时记录，点击时只读，不重新计算布局。
    func hit(at point: CGPoint) -> CanvasHit? {
        for (rect, content, anchorToolID) in badgeRects where rect.contains(point) {
            return .badge(content, anchorToolID)
        }
        return nil
    }

    override func draw(_ rect: CGRect) {
        guard let row, let style else { return }
        switch row.kind {
        case .userText:
            drawUserBubble(rect, style: style)
        case .attachments(let paths):
            drawAttachments(paths, in: rect)
        case .audioMessage:
            break // [S180/S182] 由 cell 的 audioControl（UIKit）画可播放卡片
        case .header(let name):
            drawHeader(name, in: rect)
        case .assistantText:
            textLayout?.draw(in: rect)
        case .indicators(let indicators):
            drawIndicators(indicators)
        case .status(let status):
            drawStatus(status, in: rect)
        case .compactedContext:
            drawCompactedContext(in: rect)
        }
    }

    /// [S160] 折叠上方的可见锚点：小胶囊居中，SF 压缩图标 +「已压缩上下文」。
    /// 只表示「锚点之上已压成摘要」；真正截断仍在 buildHistory，本行不入 markdown/模型上下文。
    private func drawCompactedContext(in rect: CGRect) {
        let text = String(localized: "context_compacted_marker")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: UIColor.secondaryLabel
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let symbolSide: CGFloat = 14
        let spacing: CGFloat = 5
        let totalWidth = symbolSide + spacing + textSize.width
        let chipWidth = min(rect.width, totalWidth + 24)
        let chipRect = CGRect(x: (rect.width - chipWidth) / 2,
                              y: (rect.height - 24) / 2,
                              width: chipWidth, height: 24)
        // [S161] 胶囊两侧虚线的终点就是内容边界（rect 宽＝RowTable.textWidth，左右各16pt
        // 语义边界），中间留 8pt 断开，不压到胶囊。
        if let ctx = UIGraphicsGetCurrentContext() {
            let gap: CGFloat = 8
            let lineWidth: CGFloat = 1
            let leftEnd = chipRect.minX - gap
            let rightStart = chipRect.maxX + gap
            ctx.saveGState()
            ctx.setStrokeColor(UIColor.separator.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            if leftEnd > 1 {
                ctx.move(to: CGPoint(x: 0, y: rect.midY))
                ctx.addLine(to: CGPoint(x: leftEnd, y: rect.midY))
            }
            if rightStart < rect.width - 1 {
                ctx.move(to: CGPoint(x: rightStart, y: rect.midY))
                ctx.addLine(to: CGPoint(x: rect.width, y: rect.midY))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
        UIColor.secondarySystemFill.setFill()
        UIBezierPath(roundedRect: chipRect, cornerRadius: 12).fill()
        let contentX = chipRect.midX - totalWidth / 2
        if let image = UIImage(systemName: "arrow.down.right.and.arrow.up.left",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 11,
                                                                              weight: .semibold)) {
            image.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: contentX, y: (rect.height - symbolSide) / 2,
                                 width: symbolSide, height: symbolSide))
        }
        (text as NSString).draw(in: CGRect(x: contentX + symbolSide + spacing,
                                           y: (rect.height - textSize.height) / 2,
                                           width: textSize.width, height: textSize.height),
                                withAttributes: attrs)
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
    /// 用户消息的附件 chip 行：只读相对路径，展示名与图标同源。
    private func drawAttachments(_ paths: [String], in rect: CGRect) {
        let size = ChatLayoutMetrics.queueRowHeight
        let spacing = ChatLayoutMetrics.queueRowSpacing
        var x: CGFloat = 0
        for path in paths.prefix(ChatLayoutMetrics.indicatorMaxVisible) where x < rect.width {
            let width = min(120, rect.width - x)
            let chip = CGRect(x: x, y: 0, width: width, height: size)
            let chipPath = UIBezierPath(roundedRect: chip, cornerRadius: 10)
            UIColor.secondarySystemFill.setFill()
            chipPath.fill()
            let kind = AttachmentKind.from(ext: (path as NSString).pathExtension)
            if let image = UIImage(systemName: kind.icon,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)) {
                image.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: x + 8, y: (size - 15) / 2, width: 15, height: 15))
            }
            ((path as NSString).lastPathComponent as NSString).draw(
                in: CGRect(x: x + 28, y: (size - 16) / 2, width: width - 34, height: 16),
                withAttributes: [.font: UIFont.systemFont(ofSize: 12),
                                 .foregroundColor: UIColor.secondaryLabel,
                                 .paragraphStyle: truncatingParagraph()])
            x += width + spacing
        }
        let remaining = paths.count - ChatLayoutMetrics.indicatorMaxVisible
        if remaining > 0, x < rect.width {
            ("+\(remaining)" as NSString).draw(
                in: CGRect(x: x, y: 0, width: 36, height: size),
                withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                                 .foregroundColor: UIColor.secondaryLabel,
                                 .paragraphStyle: centeredParagraph()])
        }
    }

    private func drawHeader(_ name: String, in rect: CGRect) {
        ("✨" as NSString).draw(in: CGRect(x: 0, y: 2, width: 22, height: 22),
                               withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        (name as NSString).draw(in: CGRect(x: 26, y: 3, width: rect.width - 26, height: 21),
                                withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                                                 .foregroundColor: UIColor.label])
    }

    /// [S145] 指示器布局/命中共用的唯一槽位计算：drawIndicators 与 render(hitRect) 都调它。
    private func badgeSlots(for indicators: [Indicator]) -> [BadgeSlot] {
        // [S86] 同一轮的所有工具共用「这一个 badge → 整组工具」的 content：
        // 点任意一颗工具球打开后左右滑动可翻看同一轮其它工具。
        let groupTools: [ToolDetail] = indicators.compactMap {
            if case .tool(let detail) = $0 { return detail }
            return nil
        }
        let badges = indicators.map { IndicatorPresentation.badge(for: $0, groupTools: groupTools) }
        let visible = Array(badges.prefix(ChatLayoutMetrics.indicatorMaxVisible))
        let remaining = Array(badges.dropFirst(ChatLayoutMetrics.indicatorMaxVisible))
        var slots: [BadgeSlot] = []
        var x: CGFloat = 0
        for badge in visible {
            let width = badgeWidth(badge)
            slots.append(BadgeSlot(badge: badge, x: x, width: width))
            x += width + ChatLayoutMetrics.indicatorSpacing
        }
        if !remaining.isEmpty {
            // 每个 tool badge 的 content 已是整组，不能 flatMap（会重复）；overflow 也指向整组。
            var seen = Set<UUID>()
            let details = groupTools.filter { seen.insert($0.id).inserted }
            let badge = IndicatorPresentation.overflow(details)
            slots.append(BadgeSlot(badge: badge, x: x, width: badgeWidth(badge)))
        }
        return slots
    }

    private func badgeWidth(_ badge: IndicatorBadge) -> CGFloat {
        switch badge.layout {
        case .capsule: return ChatLayoutMetrics.indicatorCapsuleWidth
        case .circle, .overflow: return ChatLayoutMetrics.indicatorSize
        }
    }

    /// 本轮全部指示器统一经 IndicatorPresentation 转成同一种 badge，再逐个用 drawBadge 画。
    private func drawIndicators(_ indicators: [Indicator]) {
        for slot in badgeSlots(for: indicators) {
            _ = drawBadge(slot.badge, at: slot.x)
        }
    }

    /// **所有指示器共用的唯一绘制函数**：改这里，思考/工具/+N 一起变。
    private func drawBadge(_ badge: IndicatorBadge, at x: CGFloat) -> CGFloat {
        let size = ChatLayoutMetrics.indicatorSize
        let width = badgeWidth(badge)
        let frame = CGRect(x: x, y: 0, width: width, height: size)
        let path = UIBezierPath(roundedRect: frame, cornerRadius: size / 2)
        UIColor.secondarySystemBackground.setFill()
        path.fill()
        let color = badge.tone.uiColor
        color.setStroke()
        // [S140] 之前用同一 path.lineWidth=1 + path.stroke()：描边骑在 frame 边缘，
        // 外侧半条被 canvas 的 drawRect 裁掉，顶部/底部（以及左端圆）只剩半条 → 和
        // 子代理胶囊一样的发虚/截边问题。用 inset 0.5 的轮廓让 1pt 完整落在 frame 内。
        let borderFrame = frame.insetBy(dx: 0.5, dy: 0.5)
        let borderPath = UIBezierPath(roundedRect: borderFrame, cornerRadius: borderFrame.height / 2)
        borderPath.lineWidth = 1
        borderPath.stroke()

        let symbolBox = ChatLayoutMetrics.indicatorSymbolBox
        if let image = UIImage(systemName: badge.symbol,
                               withConfiguration: UIImage.SymbolConfiguration(
                                pointSize: ChatLayoutMetrics.indicatorSymbolSize, weight: .semibold)) {
            let centered: Bool
            if case .capsule = badge.layout { centered = false } else { centered = true }
            // [S141] 所有 SF 图标同一 15pt 字号、同一17pt槽；保持 UIImage 原始纵横比 aspect-fit。
            // 旧代码把 image 硬 draw 进 17×17 方形：person.2.fill 这类宽符号被压扁/变形，
            // 不同 SF 字形看起来大小不一。现在槽宽照旧（胶囊标签位置不变），图标按比例居中。
            let tinted = image.withTintColor(color, renderingMode: .alwaysOriginal)
            let natural = tinted.size
            if natural.width > 0, natural.height > 0 {
                let scale = min(symbolBox / natural.width, symbolBox / natural.height)
                let drawSize = CGSize(width: natural.width * scale, height: natural.height * scale)
                let slotX = centered ? x + (size - symbolBox) / 2 : x + 8
                tinted.draw(in: CGRect(x: slotX + (symbolBox - drawSize.width) / 2,
                                       y: (size - drawSize.height) / 2,
                                       width: drawSize.width, height: drawSize.height))
            }
        }
        switch badge.layout {
        case .capsule(let count):
            let labelX = x + 8 + symbolBox + 4
            (badge.label as NSString).draw(
                in: CGRect(x: labelX, y: (size - 16) / 2, width: 62, height: 16),
                withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                                 .foregroundColor: UIColor.label])
            let countText = "\(count)字" as NSString
            countText.draw(in: CGRect(x: frame.maxX - 52, y: (size - 16) / 2, width: 44, height: 16),
                           withAttributes: [.font: UIFont.monospacedSystemFont(
                                                ofSize: ChatLayoutMetrics.indicatorCountSize,
                                                weight: .regular),
                                            .foregroundColor: UIColor.tertiaryLabel,
                                            .paragraphStyle: truncatingParagraph(alignment: .right)])
        case .overflow(let count):
            ("+\(count)" as NSString).draw(
                in: frame,
                withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                                 .foregroundColor: UIColor.secondaryLabel,
                                 .paragraphStyle: centeredParagraph()])
        case .circle:
            break
        }
        return width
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

        // 回复中改为旋转缺口环（动画层），其余状态仍由本函数画静态图标。
        let animated = if case .responding = status.state { true } else { false }
        if !animated, let image = UIImage(systemName: symbolName,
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

    private func truncatingParagraph(alignment: NSTextAlignment = .left) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        return paragraph
    }

    private func centeredParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        return paragraph
    }
}


/// [S136] 附件层只承接自己子视图的触摸；空白区必须穿透，不能挡住下面 ChatSelectionTextView 的
/// 长按选中/系统菜单。附件本身（代码块滚动/复制、表格滚动、图片文件点击）保持原样。
private final class ChatAttachmentHostView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}


// MARK: - [S180] 纯音频消息播放

/// 会话里所有纯音频消息共用的播放器。
/// 播放状态放在单例中（不是 SwiftUI @State）→ 流式 reloadData / cell 复用不会打断。
@MainActor
final class VoiceAudioMessagePlayer: ObservableObject {
    static let shared = VoiceAudioMessagePlayer()

    @Published private(set) var playingURL: URL?
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0

    private var player: AVAudioPlayer?
    private var progressTask: Task<Void, Never>?

    private init() {}

    /// 点 audio 消息卡片：同一文件切换播放/暂停；另一文件则停掉旧的从头播。
    func toggle(url: URL) {
        if playingURL == url, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                progressTask?.cancel()
                progressTask = nil
            } else {
                if player.currentTime >= max(0, player.duration - 0.05) {
                    player.currentTime = 0
                    currentTime = 0
                }
                if player.play() {
                    isPlaying = true
                    startProgressTask()
                }
            }
            return
        }
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.prepareToPlay()
            player = audioPlayer
            playingURL = url
            duration = audioPlayer.duration
            currentTime = 0
            if audioPlayer.play() {
                isPlaying = true
                startProgressTask()
            }
        } catch {
            AppLogger.shared.warn("[Voice] audio message play failed: \(error.localizedDescription)",
                                  category: "Voice")
            stop()
        }
    }

    func stop() {
        progressTask?.cancel()
        progressTask = nil
        player?.stop()
        player = nil
        isPlaying = false
        playingURL = nil
        currentTime = 0
        duration = 0
    }

    private func startProgressTask() {
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, let self, self.isPlaying, let player = self.player else { return }
                self.currentTime = player.currentTime
                if !player.isPlaying || player.currentTime >= max(0, player.duration - 0.05) {
                    player.currentTime = 0
                    self.currentTime = 0
                    self.isPlaying = false
                    return
                }
            }
        }
    }
}

/// 纯音频用户消息在列表里的播放卡片（一个消息只发一个音频时即一张卡）。
@MainActor
struct ChatVoiceAudioMessageView: View {
    let urls: [URL]
    let title: String
    let bubbleColor: Color
    /// 只有输入框里的待发送语音条传这个；会话里已发出的消息不显示删除。
    var onRemove: ((URL) -> Void)? = nil
    /// 会话消息与单行文字气泡同样右侧对齐留 60pt；输入框内没这个留白，用 0。
    var leadingInset: CGFloat = ChatLayoutMetrics.bubbleLeadingSpacer

    var body: some View {
        VStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
            ForEach(Array(urls.enumerated()), id: \.offset) { _, url in
                ChatVoiceAudioMessageRow(url: url, title: title, bubbleColor: bubbleColor,
                                         onRemove: onRemove, leadingInset: leadingInset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

@MainActor
private struct ChatVoiceAudioMessageRow: View {
    let url: URL
    let title: String
    let bubbleColor: Color
    var onRemove: ((URL) -> Void)? = nil
    var leadingInset: CGFloat = ChatLayoutMetrics.bubbleLeadingSpacer

    @ObservedObject private var player = VoiceAudioMessagePlayer.shared

    private var isCurrent: Bool { player.playingURL == url }
    private var isPlaying: Bool { isCurrent && player.isPlaying }
    private var progress: Double {
        guard isCurrent, player.duration > 0 else { return 0 }
        return min(1, max(0, player.currentTime / player.duration))
    }
    private var timeText: String {
        guard isCurrent, player.duration > 0 else { return "" }
        return "\(Self.format(player.currentTime)) / \(Self.format(player.duration))"
    }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: leadingInset)
            Button { player.toggle(url: url) } label: {
                HStack(spacing: 10) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(uiColor: ChatLayoutMetrics.accentColor))
                        .frame(width: 32, height: 32)
                        .background(Color(.secondarySystemBackground), in: Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(timeText)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.12))
                                Capsule()
                                    .fill(Color(uiColor: ChatLayoutMetrics.accentColor))
                                    .frame(width: geo.size.width * progress)
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .padding(.horizontal, 12)
                .frame(width: ChatLayoutMetrics.voiceAudioBubbleWidth,
                       height: ChatLayoutMetrics.voiceAudioRowHeight)
                .background(bubbleColor)
                .clipShape(RoundedRectangle(cornerRadius: ChatLayoutMetrics.bubbleCornerRadius,
                                            style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title))
            if let onRemove {
                Button { onRemove(url) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(String(localized: "voice_input_cancel")))
            }
        }
    }

    private static func format(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}


// MARK: - [S182] 会话内语音消息卡片（纯 UIKit）

/// 音频消息行的容器：每一条音频一张卡片，靠右对齐。完全用 cell 的 bounds 绝对布局，
/// 不读取 safeAreaInsets，所以滚动到顶/键盘显隐不会把卡片挤偏。
private final class ChatVoiceAudioMessageControl: UIView {
    private var cards: [ChatVoiceAudioMessageCard] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(urls: [URL], title: String, bubbleColor: UIColor) {
        clear()
        cards = urls.map { _ in ChatVoiceAudioMessageCard() }
        for card in cards { addSubview(card) }
        for (card, url) in zip(cards, urls) {
            card.configure(url: url, title: title, bubbleColor: bubbleColor)
        }
        setNeedsLayout()
    }

    func clear() {
        for card in cards {
            card.removeFromSuperview()
            card.clear()
        }
        cards.removeAll()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cardWidth = min(ChatLayoutMetrics.voiceAudioBubbleWidth, bounds.width)
        var y: CGFloat = 0
        for card in cards {
            card.frame = CGRect(x: max(0, bounds.width - cardWidth), y: y,
                                width: cardWidth, height: ChatLayoutMetrics.voiceAudioRowHeight)
            y += ChatLayoutMetrics.voiceAudioRowHeight + ChatLayoutMetrics.queueRowSpacing
        }
    }
}

/// 单条语音消息：播放/暂停 + 标题 + 进度 + 时间。播放状态只读全局播放器
/// （VoiceAudioMessagePlayer），不把播放状态存进 cell，因此 reloadData 不会断播。
private final class ChatVoiceAudioMessageCard: UIView {
    private let playButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var url: URL?
    private var progress: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = ChatLayoutMetrics.bubbleCornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true

        playButton.tintColor = ChatLayoutMetrics.accentColor
        playButton.backgroundColor = .secondarySystemBackground
        playButton.layer.cornerRadius = 16
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail

        timeLabel.font = .systemFont(ofSize: 11)
        timeLabel.textColor = .secondaryLabel
        timeLabel.textAlignment = .right

        progressTrack.backgroundColor = UIColor.label.withAlphaComponent(0.12)
        progressTrack.layer.cornerRadius = 1.5
        progressFill.backgroundColor = ChatLayoutMetrics.accentColor
        progressFill.layer.cornerRadius = 1.5

        addSubview(playButton)
        addSubview(titleLabel)
        addSubview(timeLabel)
        addSubview(progressTrack)
        progressTrack.addSubview(progressFill)
    }

    func configure(url: URL, title: String, bubbleColor: UIColor) {
        self.url = url
        backgroundColor = bubbleColor
        titleLabel.text = title
        playButton.accessibilityLabel = title
        cancellables.removeAll()
        VoiceAudioMessagePlayer.shared.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
            .store(in: &cancellables)
        refresh()
    }

    func clear() {
        cancellables.removeAll()
        url = nil
        progress = 0
        timeLabel.text = ""
    }

    private func refresh() {
        let player = VoiceAudioMessagePlayer.shared
        let current = url != nil && player.playingURL == url
        let playing = current && player.isPlaying
        let symbol = playing ? "pause.fill" : "play.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        playButton.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        if current, player.duration > 0 {
            timeLabel.text = "\(Self.format(player.currentTime)) / \(Self.format(player.duration))"
            progress = min(1, max(0, CGFloat(player.currentTime / player.duration)))
        } else {
            timeLabel.text = ""
            progress = 0
        }
        setNeedsLayout()
    }

    @objc private func togglePlay() {
        guard let url else { return }
        VoiceAudioMessagePlayer.shared.toggle(url: url)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let buttonSide: CGFloat = 32
        playButton.frame = CGRect(x: 12, y: (h - buttonSide) / 2, width: buttonSide, height: buttonSide)
        let contentX: CGFloat = 54
        let contentWidth: CGFloat = max(0, bounds.width - contentX - 12)
        let timeWidth: CGFloat = 64
        titleLabel.frame = CGRect(x: contentX, y: 6, width: max(0, contentWidth - timeWidth - 4), height: 18)
        timeLabel.frame = CGRect(x: contentX + contentWidth - timeWidth, y: 6, width: timeWidth, height: 18)
        progressTrack.frame = CGRect(x: contentX, y: h - 15, width: contentWidth, height: 3)
        progressFill.frame = CGRect(x: 0, y: 0, width: contentWidth * progress, height: 3)
    }

    private static func format(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
