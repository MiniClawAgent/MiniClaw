import XCTest
@testable import MiniClaw

/// [阶段 4] 子代理会话镜像到 v2 真源的数据层测试。
///
/// 覆盖：
///  1. 镜像写入后，`conversations(kind=subagent)` 与 `conversation_messages` 计数正确；
///  2. `loadSubagentConversations` 读回的名称/状态/消息数正确；
///  3. 重复镜像幂等（计数不变、内容更新）；
///  4. 删除父会话时，子代理会话与消息被级联清理。
final class SubagentMirrorTests: XCTestCase {

    private var parentID: UUID!
    private var subA: UUID!
    private var subB: UUID!

    override func setUp() {
        super.setUp()
        parentID = UUID()
        subA = UUID()
        subB = UUID()
        // 建父会话（v1 行 + v2 镜像行）
        let now = Date()
        let rows = SQLiteStore.SessionPersistRows(
            id: parentID,
            title: "TEST-子代理镜像-\(parentID.uuidString.prefix(6))",
            titleIsPlaceholder: false,
            createdAt: now,
            updatedAt: now,
            modelName: "test-model",
            agentName: "test-agent",
            source: "app",
            statusRaw: "idle",
            isPinned: false,
            reviewedMessageCount: 0,
            icon: nil,
            iconColor: nil,
            iconBackgroundColor: nil,
            thinkingLevel: nil,
            summary: nil,
            compactAnchorID: nil,
            compactSummary: nil,
            disabledMCPServerIDs: nil,
            messages: []
        )
        _ = SQLiteStore.shared.saveSessionRows(rows)
    }

    override func tearDown() {
        if let parentID {
            SQLiteStore.shared.deleteSessionRows(id: parentID)
        }
        super.tearDown()
    }

    private func mirror(_ textsA: [String], _ textsB: [String]) {
        func conv(_ id: UUID, _ name: String, _ texts: [String]) -> SQLiteStore.DomainSubagentMirror {
            let now = Date().timeIntervalSince1970
            return SQLiteStore.DomainSubagentMirror(
                id: id,
                name: name,
                statusRaw: "completed",
                createdAt: now,
                updatedAt: now,
                messages: texts.map {
                    .init(id: UUID(), role: "response", text: $0, createdAt: now)
                }
            )
        }
        SQLiteStore.shared.mirrorSubagentConversations(
            parentID: parentID,
            conversations: [conv(subA, "子代理A", textsA), conv(subB, "子代理B", textsB)]
        )
    }

    func testMirrorIsIdempotentAndReadable() {
        mirror(["第一版-A1", "第一版-A2"], ["第一版-B1"])
        XCTAssertEqual(SQLiteStore.shared.subagentMirrorCount(parentID: parentID), 2)

        var loaded = SQLiteStore.shared.loadSubagentConversations(parentID: parentID)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first(where: { $0.id == subA })?.messageCount, 2)
        XCTAssertEqual(loaded.first(where: { $0.id == subB })?.messageCount, 1)

        // 二次镜像：消息数变化，但会话数不重复
        mirror(["第二版-A1"], ["第二版-B1", "第二版-B2", "第二版-B3"])
        XCTAssertEqual(SQLiteStore.shared.subagentMirrorCount(parentID: parentID), 2)
        loaded = SQLiteStore.shared.loadSubagentConversations(parentID: parentID)
        XCTAssertEqual(loaded.first(where: { $0.id == subA })?.messageCount, 1)
        XCTAssertEqual(loaded.first(where: { $0.id == subB })?.messageCount, 3)
    }

    /// `/clear` 语义：只清子代理镜像与消息，保留父会话本身（区别于删除会话）。
    func testClearSubagentMirrorKeepsParentSession() {
        mirror(["A1", "A2"], ["B1"])
        XCTAssertEqual(SQLiteStore.shared.subagentMirrorCount(parentID: parentID), 2)

        SQLiteStore.shared.deleteSubagentMirror(parentID: parentID)

        XCTAssertEqual(SQLiteStore.shared.subagentMirrorCount(parentID: parentID), 0)
        let all = SQLiteStore.shared.loadDomainSessions()
        XCTAssertTrue(all.contains(where: { $0.session.id == parentID }), "父会话必须保留")
        XCTAssertFalse(all.contains(where: { $0.session.kind == .subagent }), "子代理镜像必须清空")
    }

    /// V7：外键一致 + schema 版本正确（迁移后不得有孤儿镜像行）。
    func testForeignKeyCheckAndSchemaVersion() {
        mirror(["A1"], ["B1", "B2"])
        XCTAssertEqual(SQLiteStore.shared.foreignKeyCheckViolations(), 0, "外键必须无违例")
        XCTAssertEqual(SQLiteStore.shared.schemaUserVersion(), 2, "user_version 应为 2（Domain v2）")
    }

    func testDeletingParentCascadesSubagents() {
        mirror(["A1"], ["B1", "B2"])
        XCTAssertEqual(SQLiteStore.shared.subagentMirrorCount(parentID: parentID), 2)

        SQLiteStore.shared.deleteSessionRows(id: parentID)
        XCTAssertEqual(SQLiteStore.shared.subagentMirrorCount(parentID: parentID), 0)

        // 父会话本身也已删除
        let all = SQLiteStore.shared.loadDomainSessions()
        XCTAssertFalse(all.contains(where: { $0.session.id == parentID }))
    }
}