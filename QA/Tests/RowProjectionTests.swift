import XCTest
@testable import MiniClaw

/// 轻量 QA 套件：只测纯逻辑（不依赖视图、夹具脚本、真实模型）。
/// 这些不变量来自会话页重写的单一权威：RowProjection → HeightAuthority → TextKitLayout。
final class RowProjectionTests: XCTestCase {
    private func reasoning(_ text: String, at position: Int, order: Int, index: Int) -> RowSource.Reasoning {
        RowSource.Reasoning(id: UUID(), text: text, position: position, order: order, index: index)
    }

    private func tool(_ name: String, at position: Int, order: Int) -> RowSource.Tool {
        let id = UUID()
        let detail = ToolDetail(id: id, callID: "call-\(order)", name: name, success: true,
                                arguments: "{}", resultText: "ok", duration: 0.1,
                                wasInterrupted: false, startedAt: Date(timeIntervalSince1970: 0),
                                isRunning: false)
        return RowSource.Tool(id: id, name: name, success: true, position: position,
                              order: order, detail: detail)
    }

    private func assistant(_ content: String,
                           reasoning: [RowSource.Reasoning] = [],
                           tools: [RowSource.Tool] = [],
                           status: RowStatus? = nil) -> RowSource {
        RowSource(id: UUID(), role: .assistant, content: content, reasoning: reasoning,
                  tools: tools, status: status, headerName: "Assistant", attachments: [])
    }

    private func indicatorIDs(_ row: Row) -> [UUID]? {
        guard case .indicators(let indicators) = row.kind else { return nil }
        return indicators.map(\.id)
    }

    func testThinkingAndToolStayInOneRoundAndNextRoundIsSplit() {
        let r1 = reasoning("先查资料", at: 0, order: 1, index: 1)
        let t1 = tool("browser", at: 0, order: 2)
        let r2 = reasoning("再整理结论", at: 6, order: 3, index: 2)
        let t2 = tool("file_read", at: 6, order: 4)
        let source = assistant("AAAA\n\nBBBB", reasoning: [r1, r2], tools: [t1, t2],
                               status: RowStatus(state: .completed, elapsed: 1, speed: 2))

        let rows = RowProjection.rows(from: [source])

        XCTAssertEqual(rows.map(\.kind), [
            .header(name: "Assistant"),
            .indicators([.thinking(index: 1, id: r1.id, text: r1.text, startedAt: r1.startedAt, endedAt: r1.endedAt), .tool(t1.detail)]),
            .assistantText,
            .indicators([.thinking(index: 2, id: r2.id, text: r2.text, startedAt: r2.startedAt, endedAt: r2.endedAt), .tool(t2.detail)]),
            .assistantText,
            .status(RowStatus(state: .completed, elapsed: 1, speed: 2)),
        ])
        XCTAssertEqual(rows[2].markdown, "AAAA\n\n")
        XCTAssertEqual(rows[4].markdown, "BBBB")
        XCTAssertEqual(rows.map(\.id), [
            "\(source.id.uuidString):header",
            "\(source.id.uuidString):\(r1.id.uuidString):indicators",
            "\(source.id.uuidString):0",
            "\(source.id.uuidString):\(r2.id.uuidString):indicators",
            "\(source.id.uuidString):6",
            "\(source.id.uuidString):status",
        ])
    }

    func testHidingThinkingKeepsToolRowsAndDropsThinkingOnlyRound() {
        let r1 = reasoning("只思考的一轮", at: 0, order: 1, index: 1)
        let r2 = reasoning("第二轮思考", at: 6, order: 3, index: 2)
        let t2 = tool("browser", at: 6, order: 4)
        let source = assistant("AAAA\n\nBBBB", reasoning: [r1, r2], tools: [t2])

        let rows = RowProjection.rows(from: [source], showThinking: false)

        XCTAssertFalse(rows.contains { row in
            guard case .indicators(let items) = row.kind else { return false }
            return items.contains { if case .thinking = $0 { return true }; return false }
        })
        let indicators = rows.compactMap { self.indicatorIDs($0) }
        XCTAssertEqual(indicators, [[t2.id]])
        XCTAssertEqual(rows.compactMap { row -> String? in
            if case .assistantText = row.kind { return row.markdown }
            return nil
        }, ["AAAA\n\n", "BBBB"])
    }

    func testBlankOnlyContentDoesNotMakeAnEmptyTextRow() {
        let r1 = reasoning("思考一", at: 0, order: 1, index: 1)
        let r2 = reasoning("思考二", at: 4, order: 3, index: 2)
        let source = assistant("\n\n\n\n", reasoning: [r1, r2])

        let rows = RowProjection.rows(from: [source])

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.kind), [
            .header(name: "Assistant"),
            .indicators([.thinking(index: 1, id: r1.id, text: r1.text, startedAt: r1.startedAt, endedAt: r1.endedAt)]),
            .indicators([.thinking(index: 2, id: r2.id, text: r2.text, startedAt: r2.startedAt, endedAt: r2.endedAt)]),
        ])
        XCTAssertFalse(rows.contains { if case .assistantText = $0.kind { return true }; return false })
    }

    func testCompactedContextMarkerIsAfterAnchorMessageStatus() {
        let user = RowSource(id: UUID(), role: .user, content: "hello", reasoning: [], tools: [],
                             status: nil, headerName: "", attachments: [])
        let reply = assistant("world", status: RowStatus(state: .completed, elapsed: 1, speed: 2))

        let rows = RowProjection.rows(from: [user, reply], compactAnchorID: reply.id)

        XCTAssertEqual(rows.last?.id, "\(reply.id.uuidString):compactedContext")
        XCTAssertEqual(rows.last?.kind, .compactedContext)
        XCTAssertEqual(rows[rows.count - 2].id, "\(reply.id.uuidString):status")
    }

    func testPreCompactingMarkerIsAfterAnchorMessageAndOnlyAtThatMessage() {
        let user = RowSource(id: UUID(), role: .user, content: "hello", reasoning: [], tools: [],
                             status: nil, headerName: "", attachments: [])
        let reply = assistant("world", status: RowStatus(state: .completed, elapsed: 1, speed: 2))

        let rows = RowProjection.rows(from: [user, reply], preCompactingAnchorID: reply.id)

        XCTAssertEqual(rows.last?.id, "\(reply.id.uuidString):preCompactingContext")
        XCTAssertEqual(rows.last?.kind, .preCompactingContext)
        XCTAssertEqual(rows[rows.count - 2].kind, .status(RowStatus(state: .completed, elapsed: 1, speed: 2)))
        XCTAssertFalse(rows.contains { $0.kind == .compactedContext })
    }

    func testPreCompactingTakesPrecedenceOverCompletedAtSameAnchor() {
        let reply = assistant("world")
        let rows = RowProjection.rows(from: [reply], compactAnchorID: reply.id,
                                      preCompactingAnchorID: reply.id)
        XCTAssertEqual(rows.last?.kind, .preCompactingContext)
        XCTAssertFalse(rows.contains { $0.kind == .compactedContext })
    }

    @MainActor
    func testSnapToRoundBoundary() {
        let content = "0123456789\n\nABCDEFGHIJKLMNOPQRSTUVWXYZ" // boundary at 10 (Character offset)
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(13, in: content), 10)
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(10, in: content), 10)
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(20, in: content), 20)

        // 末尾距离在容差内：把尾部空白归到当前轮。
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(37, in: content), content.count)
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(0, in: content), 0)
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(content.count, in: content), content.count)

        // 两个候选边界时选最近的。
        let two = "AAAA\n\nBBBB\n\nCCCC"
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(8, in: two), 10)

        // Character（不是 UTF-16）偏移，中文与 emoji 都按一个字符计。
        let cjk = "你好\n\n世界"
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(3, in: cjk), 2)
        let emoji = "😀😀\n\n😀😀"
        XCTAssertEqual(MiniClawChatAdapter.snapToRoundBoundary(3, in: emoji), 2)
    }
}
