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
/// [S210] 用户附件 chip 的布局：最多平铺 3 个，超出显示 +N。整组以行宽右对齐。
/// 行宽不足时退回旧逻辑从左排并截断（保持原详情/最小宽度语义）。
enum UserAttachmentChipLayout {
    struct Item: Equatable {
        let path: String?
        let frame: CGRect
    }

    static func items(paths: [String], in rect: CGRect,
                      maxVisible: Int = ChatLayoutMetrics.indicatorMaxVisible) -> [Item] {
        let size = ChatLayoutMetrics.queueRowHeight
        let spacing = ChatLayoutMetrics.queueRowSpacing
        let visible = Array(paths.prefix(maxVisible))
        let hasOverflow = paths.count > visible.count
        let nominalWidth = min(120, rect.width)
        let nominalTotal = CGFloat(visible.count) * nominalWidth
            + CGFloat(max(0, visible.count - 1)) * spacing
            + (hasOverflow ? (visible.count > 0 ? spacing : 0) + 36 : 0)
        var x = nominalTotal <= rect.width ? rect.maxX - nominalTotal : rect.minX
        var result: [Item] = []
        for path in visible {
            let width = min(120, rect.maxX - x)
            guard width > 0 else { break }
            result.append(Item(path: path,
                               frame: CGRect(x: x, y: rect.minY, width: width, height: size)))
            x += width + spacing
        }
        if hasOverflow, x < rect.maxX {
            let width = min(36, rect.maxX - x)
            result.append(Item(path: nil,
                               frame: CGRect(x: x, y: rect.minY, width: width, height: size)))
        }
        return result
    }
}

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
    /// [S216] 图片/视频附件缩略图（78pt，与附件面板快捷选图一致）；点击进统一 FilePreviewView。
    private let mediaControl = ChatUserMediaAttachmentControl()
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
        mediaControl.isHidden = true
        contentView.addSubview(mediaControl)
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
        mediaControl.frame = contentView.bounds
        // 复用换高后按新 bounds 重摆一次附件视图，避免沿用旧 rect。
        attachmentPresenter.sync(host: attachmentHost, layout: renderedLayout,
                                 rect: contentView.bounds)
        updateRespondingRing()
    }

    /// [S146] 给挂在外层 collectionView 的持久 tap 做命中查询（point 为传入 view 坐标系）。
    /// [S217] 图片/视频缩略图命中：返回应当预览的本地 URL。
    func mediaAttachmentHit(at point: CGPoint, in view: UIView) -> URL? {
        guard let row = renderedRow, case .attachments(let paths) = row.kind,
              UserAttachmentMediaPolicy.isVisualOnly(paths), !mediaControl.isHidden else { return nil }
        return mediaControl.mediaURL(at: point, in: view)
    }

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
        // [S216] 纯图片/视频附件行：用异步加载的 78pt 缩略图控件替换 canvas 的旧文件 chip。
        if case .attachments(let paths) = row.kind,
           UserAttachmentMediaPolicy.isVisualOnly(paths),
           let base = audioBaseDirectory {
            mediaControl.configure(paths: paths, baseDirectory: base)
            mediaControl.isHidden = false
        } else {
            mediaControl.isHidden = true
            mediaControl.clear()
        }
        setNeedsLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        attachmentPresenter.clear()
        audioControl.isHidden = true
        audioControl.clear()
        mediaControl.isHidden = true
        mediaControl.clear()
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
        guard let row = renderedRow else { return nil }
        // [S232] 压缩状态指示器只是状态提示，不是锚点消息本身：不能响应长按菜单。
        switch row.kind {
        case .compactedContext, .preCompactingContext: return nil
        default: break
        }
        guard let menu = menuProvider?(row.messageID), !menu.children.isEmpty else { return nil }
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
        // [S203] 状态行没有 badge 图块，但整行可点开「回复快照」卡；命中用当前 layout 后的整行 bounds。
        if let row, case .status(let status) = row.kind, bounds.contains(point) {
            return .badge(.replyStatus(messageID: row.messageID, status: status), nil)
        }
        return nil
    }

    override func draw(_ rect: CGRect) {
        guard let row, let style else { return }
        switch row.kind {
        case .userText:
            drawUserBubble(rect, style: style)
        case .attachments(let paths):
            if !UserAttachmentMediaPolicy.isVisualOnly(paths) {
                drawAttachments(paths, in: rect)
            }
        case .audioMessage:
            break // [S180/S182] 由 cell 的 audioControl（UIKit）画可播放卡片
        case .header(let name):
            drawHeader(name, in: rect)
        case .remoteHeader(let name, let avatar):
            drawHeader(name, avatar: avatar, in: rect)
        case .assistantText:
            textLayout?.draw(in: rect)
        case .indicators(let indicators):
            drawIndicators(indicators)
        case .status(let status):
            drawStatus(status, in: rect)
        case .compactedContext:
            drawCompactedContext(in: rect, marker: String(localized: "context_compacted_marker"))
        case .preCompactingContext:
            drawCompactedContext(in: rect, marker: String(localized: "context_precompacting_marker"))
        }
    }

    /// [S160] 折叠上方的可见锚点：SF 压缩图标 + 文案居中，两侧 1pt 虚线伸到内容边界。
    /// [S232] 去掉文字的胶囊底色（只保留虚线 + 图标 + 文案）；预压缩与已压缩共用此绘制。
    /// 只表示「锚点之上已压成摘要」；真正截断仍在 buildHistory，本行不入 markdown/模型上下文。
    private func drawCompactedContext(in rect: CGRect, marker: String) {
        let text = marker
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
    /// 用户消息的附件 chip 行：只读相对路径，展示名与图标同源；整组靠右对齐。
    private func drawAttachments(_ paths: [String], in rect: CGRect) {
        let size = ChatLayoutMetrics.queueRowHeight
        let remaining = max(0, paths.count - ChatLayoutMetrics.indicatorMaxVisible)
        for item in UserAttachmentChipLayout.items(paths: paths, in: rect) {
            let chip = item.frame
            guard let path = item.path else {
                ("+\(remaining)" as NSString).draw(
                    in: chip,
                    withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                                     .foregroundColor: UIColor.secondaryLabel,
                                     .paragraphStyle: centeredParagraph()])
                continue
            }
            let chipPath = UIBezierPath(roundedRect: chip, cornerRadius: 10)
            UIColor.secondarySystemFill.setFill()
            chipPath.fill()
            let kind = AttachmentKind.from(ext: (path as NSString).pathExtension)
            if let image = UIImage(systemName: kind.icon,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)) {
                image.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: chip.minX + 8, y: (size - 15) / 2, width: 15, height: 15))
            }
            ((path as NSString).lastPathComponent as NSString).draw(
                in: CGRect(x: chip.minX + 28, y: (size - 16) / 2, width: chip.width - 34, height: 16),
                withAttributes: [.font: UIFont.systemFont(ofSize: 12),
                                 .foregroundColor: UIColor.secondaryLabel,
                                 .paragraphStyle: truncatingParagraph()])
        }
    }

    private func drawHeader(_ name: String, avatar: String = "✨", in rect: CGRect) {
        (avatar as NSString).draw(in: CGRect(x: 0, y: 2, width: 22, height: 22),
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
        case .capsule(let durationText): return capsuleWidth(label: badge.label, durationText: durationText)
        case .circle, .overflow: return ChatLayoutMetrics.indicatorSize
        }
    }

    private func indicatorLabelFont() -> UIFont { .systemFont(ofSize: 13, weight: .semibold) }
    private func indicatorTimeFont() -> UIFont {
        .monospacedDigitSystemFont(ofSize: ChatLayoutMetrics.indicatorTimeSize, weight: .regular)
    }
    private func indicatorLabelSize(_ label: String) -> CGSize {
        (label as NSString).size(withAttributes: [.font: indicatorLabelFont()])
    }
    private func indicatorTimeSize(_ text: String) -> CGSize {
        (text as NSString).size(withAttributes: [.font: indicatorTimeFont()])
    }

    /// [S188] 胶囊按内容收缩（最大 150pt）：图标 + 深度思考 + 紧贴其后的耗时。
    /// 文字/耗时分别用实测行高在 36pt 胶囊里垂直居中，不再固定 16pt rect 顶对齐。
    private func capsuleWidth(label: String, durationText: String?) -> CGFloat {
        let labelSize = indicatorLabelSize(label)
        let timeSize = durationText.map(indicatorTimeSize) ?? .zero
        let timePart = durationText == nil ? 0 : 4 + timeSize.width
        let content = 8 + ChatLayoutMetrics.indicatorSymbolBox + 4 + labelSize.width + timePart + 10
        return min(ChatLayoutMetrics.indicatorCapsuleWidth, ceil(content))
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
        if badge.showsSymbol,
           let image = UIImage(systemName: badge.symbol,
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
        case .capsule(let durationText):
            let labelX = x + 8 + symbolBox + 4
            let labelSize = indicatorLabelSize(badge.label)
            let labelRect = CGRect(x: labelX,
                                   y: (size - labelSize.height) / 2,
                                   width: ceil(labelSize.width),
                                   height: ceil(labelSize.height))
            (badge.label as NSString).draw(
                in: labelRect,
                withAttributes: [.font: indicatorLabelFont(), .foregroundColor: UIColor.label])
            if let durationText, !durationText.isEmpty {
                let timeSize = indicatorTimeSize(durationText)
                let timeX = labelX + labelSize.width + 4
                let timeRect = CGRect(x: timeX,
                                      y: (size - timeSize.height) / 2,
                                      width: ceil(timeSize.width),
                                      height: ceil(timeSize.height))
                (durationText as NSString).draw(
                    in: timeRect,
                    withAttributes: [.font: indicatorTimeFont(),
                                     .foregroundColor: UIColor.tertiaryLabel])
            }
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


// MARK: - [S199] 语音进度时间文本（输入框 + 会话音频卡共用）

enum VoiceAudioTimeFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    /// 始终「当前 / 总时长」；未播放时当前时间是 0:00，不能只显示总时长。
    static func progress(current: TimeInterval, total: TimeInterval) -> String {
        let safeTotal = max(0, total)
        let safeCurrent = min(max(0, current), safeTotal)
        return "\(clock(safeCurrent)) / \(clock(safeTotal))"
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
    /// [S189] 文件总时长缓存：未播放时也显示录制总时长（输入框语音条 + 会话语音卡共用）。
    private var durationCache: [URL: TimeInterval] = [:]

    private init() {}

    /// 未播放也能拿到的总时长；先查缓存/当前 player，再懒加载 AVAudioPlayer 读 duration。
    func totalDuration(for url: URL) -> TimeInterval? {
        if playingURL == url, duration > 0 { return duration }
        if let cached = durationCache[url], cached > 0 { return cached }
        guard let audioPlayer = try? AVAudioPlayer(contentsOf: url) else { return nil }
        audioPlayer.prepareToPlay()
        let value = audioPlayer.duration
        guard value > 0 else { return nil }
        durationCache[url] = value
        return value
    }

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
                // [S243] 不能按 duration-0.05 提前收尾：此时 AVAudioPlayer 仍可能 isPlaying=true，
                // 把 currentTime 归 0 会让它从开头继续播一遍（用户听到语音播放两次）。
                // 只在系统真的播完（isPlaying=false）后归零，并先 stop 确保不会续播。
                if !player.isPlaying {
                    player.stop()
                    player.currentTime = 0
                    self.currentTime = 0
                    self.isPlaying = false
                    return
                }
            }
        }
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
        let cardWidth = min(ChatLayoutMetrics.voiceAudioBubbleWidth,
                            cards.map { $0.preferredWidth(maxWidth: bounds.width) }.max() ?? 0)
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
    private var url: URL?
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

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        timeLabel.textAlignment = .left

        addSubview(playButton)
        addSubview(titleLabel)
        addSubview(timeLabel)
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
        timeLabel.text = ""
    }

    private func refresh() {
        let player = VoiceAudioMessagePlayer.shared
        let current = url != nil && player.playingURL == url
        let playing = current && player.isPlaying
        let symbol = playing ? "pause.fill" : "play.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        playButton.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        // [S199] 未播放也直接显示「0:00 / 总时长」，不要点了播放才出现当前时间。
        let total = url.flatMap { player.totalDuration(for: $0) } ?? 0
        if total > 0 {
            let elapsed = current ? player.currentTime : 0
            timeLabel.text = VoiceAudioTimeFormat.progress(current: elapsed, total: total)
        } else {
            timeLabel.text = ""
        }
        setNeedsLayout()
    }

    @objc private func togglePlay() {
        guard let url else { return }
        VoiceAudioMessagePlayer.shared.toggle(url: url)
    }

    /// [S210] 去掉进度条和大段空白：宽度只包住「播放键 + 标题 + 紧跟的时间」。
    /// 时长算出来后会稍宽一点；容器在下一次 layout 用同一公式重算卡片宽度。
    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        let title = ceil(titleLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 18)).width)
        let time = ceil(timeLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 18)).width)
        let timePart = time > 0 ? 6 + time : 0
        return min(maxWidth, 54 + title + timePart + 12)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let buttonSide: CGFloat = 32
        playButton.frame = CGRect(x: 12, y: (h - buttonSide) / 2, width: buttonSide, height: buttonSide)
        let contentX: CGFloat = 54
        let contentWidth = max(0, bounds.width - contentX - 12)
        let timeWidth = ceil(timeLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 18)).width)
        let gap: CGFloat = timeWidth > 0 ? 6 : 0
        let titleWidth = min(ceil(titleLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 18)).width),
                             max(0, contentWidth - timeWidth - gap))
        let labelY = (h - 18) / 2
        titleLabel.frame = CGRect(x: contentX, y: labelY, width: titleWidth, height: 18)
        timeLabel.frame = CGRect(x: contentX + titleWidth + gap, y: labelY, width: timeWidth, height: 18)
    }
}


// MARK: - [S216] 用户消息里的图片/视频缩略图

/// 行内媒体缩略图容器：最多 3 个 78pt 方形 + `+N`，整组靠右；
/// 与 ChatAttachmentPanel.recentStrip 的 78pt/14pt/10pt 同源（常量单一口径）。
private final class ChatUserMediaAttachmentControl: UIView {
    private let spacing: CGFloat = 10
    private var tiles: [ChatUserMediaThumbnailView] = []
    private let overflowLabel = UILabel()
    private var allPaths: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        overflowLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        overflowLabel.textColor = .secondaryLabel
        overflowLabel.textAlignment = .center
        overflowLabel.backgroundColor = .secondarySystemFill
        overflowLabel.layer.cornerRadius = ChatLayoutMetrics.attachmentThumbnailCornerRadius
        overflowLabel.layer.cornerCurve = .continuous
        overflowLabel.clipsToBounds = true
        overflowLabel.isHidden = true
        addSubview(overflowLabel)
        // [S217] 不让子控件自己抢触摸；统一由 collectionView 的持久 tap 命中（同指示器 S146，
        // 流式 reloadData 也不会丢手势）。几何命中仍走 mediaAttachmentHit。
        isUserInteractionEnabled = false
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(paths: [String], baseDirectory: URL) {
        clear()
        allPaths = paths
        for path in paths.prefix(ChatLayoutMetrics.indicatorMaxVisible) {
            let tile = ChatUserMediaThumbnailView()
            let url = baseDirectory.appendingPathComponent(path)
            let kind = AttachmentKind.from(ext: (path as NSString).pathExtension)
            tile.configure(url: url, isVideo: kind == .video,
                           accessibilityLabel: (path as NSString).lastPathComponent)
            addSubview(tile)
            tiles.append(tile)
        }
        setNeedsLayout()
    }

    func clear() {
        allPaths = []
        for tile in tiles {
            tile.clear()
            tile.removeFromSuperview()
        }
        tiles.removeAll()
        overflowLabel.isHidden = true
    }

    /// [S217] collectionView 持久 tap 用：把屏幕坐标换成行内坐标，落在哪张缩略图上就取它的 URL。
    func mediaURL(at point: CGPoint, in view: UIView) -> URL? {
        guard !isHidden else { return nil }
        let local = convert(point, from: view)
        for tile in tiles where !tile.isHidden && tile.frame.contains(local) {
            return tile.sourceURL
        }
        return nil
    }

    private func totalWidth(visible: Int, overflow: Bool) -> CGFloat {
        let side = ChatLayoutMetrics.attachmentThumbnailSize
        return CGFloat(visible) * side
            + CGFloat(max(0, visible - 1)) * spacing
            + (overflow ? (visible > 0 ? spacing : 0) + side : 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !tiles.isEmpty else { return }
        let side = ChatLayoutMetrics.attachmentThumbnailSize
        var visible = min(tiles.count, allPaths.count)
        while visible > 1 && totalWidth(visible: visible, overflow: allPaths.count > visible) > bounds.width {
            visible -= 1
        }
        let hidden = max(0, allPaths.count - visible)
        let showOverflow = hidden > 0 && totalWidth(visible: visible, overflow: true) <= bounds.width
        let total = totalWidth(visible: visible, overflow: showOverflow)
        var x = max(0, bounds.maxX - total)
        let y = max(0, (bounds.height - side) / 2)
        for (index, tile) in tiles.enumerated() {
            tile.isHidden = index >= visible
            if index < visible {
                tile.frame = CGRect(x: x, y: y, width: side, height: side)
                x += side + spacing
            }
        }
        if showOverflow {
            overflowLabel.text = "+\(hidden)"
            overflowLabel.frame = CGRect(x: x, y: y, width: side, height: side)
            overflowLabel.isHidden = false
        } else {
            overflowLabel.isHidden = true
        }
    }
}

private final class ChatUserMediaThumbnailView: UIView {
    private let imageView = UIImageView()
    private let playIcon = UIImageView()
    private var mediaURL: URL?
    var sourceURL: URL? { mediaURL }
    private var loadGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = ChatLayoutMetrics.attachmentThumbnailCornerRadius
        layer.cornerCurve = .continuous
        backgroundColor = .secondarySystemBackground
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)
        playIcon.image = UIImage(systemName: "play.circle.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .regular))
        playIcon.tintColor = .white.withAlphaComponent(0.9)
        playIcon.contentMode = .center
        playIcon.isHidden = true
        playIcon.isUserInteractionEnabled = false
        addSubview(playIcon)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(url: URL, isVideo: Bool, accessibilityLabel: String) {
        loadGeneration += 1
        let generation = loadGeneration
        mediaURL = url
        self.accessibilityLabel = accessibilityLabel
        imageView.backgroundColor = isVideo ? .black : .clear
        playIcon.isHidden = !isVideo
        if isVideo {
            imageView.image = ChatImageLoader.cachedVideoThumbnail(url)
            ChatImageLoader.loadVideoThumbnail(url) { [weak self] image in
                guard let self, self.loadGeneration == generation else { return }
                if let image { self.imageView.image = image }
            }
        } else {
            imageView.image = ChatImageLoader.cached(url)
            ChatImageLoader.load(url) { [weak self] image in
                guard let self, self.loadGeneration == generation else { return }
                if let image { self.imageView.image = image }
            }
        }
        setNeedsLayout()
    }

    func clear() {
        loadGeneration += 1
        mediaURL = nil
        imageView.image = nil
        playIcon.isHidden = true
        accessibilityLabel = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        playIcon.frame = bounds
    }

}
