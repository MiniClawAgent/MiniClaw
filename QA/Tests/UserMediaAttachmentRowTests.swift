import XCTest
import UIKit
@testable import MiniClaw

/// S216：用户消息图片/视频附件走附件面板快捷选图同尺寸的缩略图行。
final class UserMediaAttachmentRowTests: XCTestCase {
    func testVisualOnlyPolicy() {
        XCTAssertTrue(UserAttachmentMediaPolicy.isVisualOnly(["attachments/a.png", "attachments/b.mp4"]))
        XCTAssertTrue(AttachmentKind.from(ext: "heic").isVisualMedia)
        XCTAssertFalse(UserAttachmentMediaPolicy.isVisualOnly(["attachments/a.png", "attachments/b.pdf"]))
        XCTAssertFalse(UserAttachmentMediaPolicy.isVisualOnly(["attachments/a.wav"]))
        XCTAssertFalse(UserAttachmentMediaPolicy.isVisualOnly([]))
    }

    @MainActor
    func testVisualOnlyAttachmentRowUsesThumbnailHeight() {
        let style = ChatTextStyle(
            bodyFont: .systemFont(ofSize: 16.5),
            codeFont: .monospacedSystemFont(ofSize: 14, weight: .regular),
            bodyLineSpacing: 16.5 * 0.25,
            userTextColor: .label,
            assistantTextColor: .label,
            linkColor: .systemBlue,
            userBubbleColor: .tertiarySystemFill,
            codeBackground: .secondarySystemBackground,
            codePlainColor: .label,
            inlineCodeBackground: .secondarySystemFill,
            inlineCodeColor: .label
        )
        let source = RowSource(id: UUID(), role: .user, content: "看图", reasoning: [], tools: [],
                               status: nil, headerName: "", attachments: ["attachments/a.png"])
        let table = HeightAuthority.buildTable(rows: RowProjection.rows(from: [source]),
                                               textWidth: 343, style: style)
        XCTAssertEqual(table.rows.map(\.kind), [.userText, .attachments(["attachments/a.png"])])
        XCTAssertEqual(table.heights[1], ChatLayoutMetrics.attachmentThumbnailSize)
        XCTAssertEqual(ChatLayoutMetrics.attachmentThumbnailSize, 78)
    }
}
