import UIKit

/// GFM 表格的**唯一渲染件**：按单元格内容算列宽，画成一张圆角卡片图片。
/// 卡片作为 attachment 交给 TextKit，高度仍由那一次排版决定，不引入第二套宽度/高度口径。
enum MarkdownTableArtwork {
    private static let rowHeight: CGFloat = 32
    private static let headerHeight: CGFloat = 34
    private static let cellPadding: CGFloat = 10
    private static let cornerRadius: CGFloat = 8

    static func image(rows: [[String]], style: ChatTextStyle,
                      maxWidth: CGFloat) -> UIImage? {
        guard !rows.isEmpty else { return nil }
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return nil }
        let headFont = UIFont.systemFont(ofSize: style.bodyFont.pointSize, weight: .semibold)
        let bodyFont = style.bodyFont

        // 列宽来自同一份字号测量，总宽不超过排版宽度（单一宽度口径）。
        var widths = [CGFloat](repeating: cellPadding * 2 + 40, count: columns)
        for row in rows {
            for (index, cell) in row.enumerated() {
                let head = (cell as NSString).size(withAttributes: [.font: headFont]).width
                let body = (cell as NSString).size(withAttributes: [.font: bodyFont]).width
                widths[index] = max(widths[index], ceil(max(head, body)) + cellPadding * 2)
            }
        }
        let total = widths.reduce(0, +)
        if total > maxWidth {
            let scale = maxWidth / total
            widths = widths.map { $0 * scale }
        }
        let size = CGSize(width: ceil(widths.reduce(0, +)),
                          height: headerHeight + CGFloat(max(0, rows.count - 1)) * rowHeight)
        guard size.width > 0, size.height > 0 else { return nil }

        return UIGraphicsImageRenderer(size: size).image { _ in
            let card = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                                    cornerRadius: cornerRadius)
            UIColor.secondarySystemBackground.setFill()
            card.fill()
            UIColor.separator.setStroke()
            card.stroke()

            // 表头底色
            let header = UIBezierPath(roundedRect: CGRect(x: 0, y: 0,
                                                          width: size.width,
                                                          height: headerHeight),
                                      cornerRadius: cornerRadius)
            UIColor.tertiarySystemFill.setFill()
            header.fill()

            UIColor.separator.withAlphaComponent(0.6).setStroke()
            var x: CGFloat = 0
            for width in widths.dropLast() {
                x += width
                let line = UIBezierPath()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                line.lineWidth = 0.5
                line.stroke()
            }
            var y = headerHeight
            for _ in rows.dropFirst() {
                let line = UIBezierPath()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                line.lineWidth = 0.5
                line.stroke()
                y += rowHeight
            }

            // 单元格文字
            for (rowIndex, row) in rows.enumerated() {
                let top = rowIndex == 0 ? 0 : headerHeight + CGFloat(rowIndex - 1) * rowHeight
                let height = rowIndex == 0 ? headerHeight : rowHeight
                var left: CGFloat = 0
                for (column, cell) in row.enumerated() {
                    let width = widths[column]
                    let rect = CGRect(x: left + cellPadding, y: top,
                                      width: max(0, width - cellPadding * 2), height: height)
                    (cell as NSString).draw(in: rect, withAttributes: [
                        .font: rowIndex == 0 ? headFont : bodyFont,
                        .foregroundColor: UIColor.label,
                        .paragraphStyle: clippingParagraph()
                    ])
                    left += width
                }
            }
        }
    }

    private static func clippingParagraph() -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }
}
