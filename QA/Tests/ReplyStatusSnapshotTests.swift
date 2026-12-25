import XCTest
@testable import MiniClaw

/// S203：消息状态指示器（完成/暂停/失败等）快照卡的数据层。
final class ReplyStatusSnapshotTests: XCTestCase {
    func testReplyTokenUsageDerivedBreakdown() {
        let usage = ReplyTokenUsage(input: 1000, output: 200, cachedRead: 750, cachedWrite: 250)
        XCTAssertEqual(usage.total, 1200)
        XCTAssertEqual(usage.uncachedInput, 250)
        XCTAssertEqual(usage.cacheHitRate ?? -1, 0.75, accuracy: 0.0001)

        let empty = ReplyTokenUsage()
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.uncachedInput, 0)
        XCTAssertNil(empty.cacheHitRate)
    }

    func testRowProjectionCarriesReplySnapshotIntoStatus() {
        let finished = Date(timeIntervalSince1970: 1_798_214_062)
        let usage = ReplyTokenUsage(input: 23717, output: 293, cachedRead: 18432, cachedWrite: 5285)
        let message = ChatMessage(role: .assistant, content: "done")
        message.replyModelName = "Deepseek V4.1 Flash 1214"
        message.replyFinishedAt = finished
        message.replyUsage = usage

        let source = RowSource.make(from: message)
        XCTAssertEqual(source.status?.modelName, "Deepseek V4.1 Flash 1214")
        XCTAssertEqual(source.status?.finishedAt, finished)
        XCTAssertEqual(source.status?.tokenUsage, usage)
        XCTAssertEqual(source.status?.tokenUsage?.uncachedInput, 5285)

        // 失败消息的完整错误文本必须原样进入状态行数据，不被 60 字截断。
        let errorText = "本轮执行失败：Param max_tokens must be [1, 393216] — 这是一条超过六十个字符的完整错误详情，用于确认快照卡拿到的是完整值而不是状态行的缩略文本。"
        message.errorText = errorText
        message.errorKind = "unknown"
        let failed = RowSource.make(from: message)
        XCTAssertEqual(failed.status?.state, .error(message: errorText, kind: "unknown"))
    }

    func testDomainMetricsRoundTripKeepsReplySnapshot() throws {
        let finished = Date(timeIntervalSince1970: 1_798_214_062)
        let usage = ReplyTokenUsage(input: 1000, output: 200, cachedRead: 750, cachedWrite: 250)
        var original = Message(id: UUID(), seq: 3, role: .assistant, blocks: [], outcome: .completed)
        original.replyModelName = "Deepseek V4.1 Flash 1214"
        original.replyFinishedAt = finished
        original.replyUsageJSON = String(data: try JSONEncoder().encode(usage), encoding: .utf8)

        let json = SQLiteStore.domainMetricsJSON(original)
        var restored = Message(id: original.id, seq: original.seq, role: .assistant, blocks: [], outcome: .completed)
        SQLiteStore.applyDomainMetrics(json, to: &restored)
        XCTAssertEqual(restored.replyModelName, original.replyModelName)
        XCTAssertEqual(restored.replyFinishedAt, original.replyFinishedAt)
        XCTAssertEqual(try JSONDecoder().decode(ReplyTokenUsage.self,
                                                  from: Data(try XCTUnwrap(restored.replyUsageJSON).utf8)),
                       usage)
    }
}
