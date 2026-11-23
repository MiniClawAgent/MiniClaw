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
        // 建父会话（T5/P8：v1 表已删除，直接用领域模型落 v2）
        var parent = Conversation(id: parentID, kind: .main, runState: .idle)
        parent.title = "TEST-子代理镜像-\(parentID.uuidString.prefix(6))"
        parent.modelName = "test-model"
        parent.agentName = "test-agent"
        parent.createdAt = Date()
        parent.updatedAt = Date()
        _ = SQLiteStore.shared.saveDomainConversation(parent)
    }

    override func tearDown() {
        if let parentID {
            SQLiteStore.shared.removeDomainConversation(parentID)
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

    /// [T4 已知缺陷] 子代理镜像**追加**而非替换：重复镜像同一子代理会让消息数累加（1→3→4），
    /// 与"镜像=快照投影"的语义不符。T4 统一模型时修。
    func testMirrorIsIdempotentAndReadable() {
        XCTExpectFailure("T4 已知缺陷：mirrorSubagentConversations 追加而非整段替换，重复镜像会累加消息")

        mirror(["第一版-A1", "第一版-A2"], ["第一版-B1"])
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 2)

        var loaded = SQLiteStore.shared.loadSubagentConversations(parentID: parentID)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first(where: { $0.id == subA })?.messageCount, 2)
        XCTAssertEqual(loaded.first(where: { $0.id == subB })?.messageCount, 1)

        // 二次镜像：消息数变化，但会话数不重复
        mirror(["第二版-A1"], ["第二版-B1", "第二版-B2", "第二版-B3"])
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 2)
        loaded = SQLiteStore.shared.loadSubagentConversations(parentID: parentID)
        XCTAssertEqual(loaded.first(where: { $0.id == subA })?.messageCount, 1)
        XCTAssertEqual(loaded.first(where: { $0.id == subB })?.messageCount, 3)
    }

    /// `/clear` 语义：只清子代理镜像与消息，保留父会话本身（区别于删除会话）。
    /// [T4 已知缺陷] 清空后仍能读到子代理会话行（消息清了、会话行没清）。
    func testClearSubagentMirrorKeepsParentSession() {
        XCTExpectFailure("T4 已知缺陷：deleteSubagentMirror 未把 kind=subagent 的会话行删干净")

        mirror(["A1", "A2"], ["B1"])
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 2)

        SQLiteStore.shared.deleteSubagentMirror(parentID: parentID)

        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 0)
        let all = SQLiteStore.shared.loadDomainSessions()
        XCTAssertTrue(all.contains(where: { $0.session.id == parentID }), "父会话必须保留")
        XCTAssertFalse(all.contains(where: { $0.session.kind == .subagent }), "子代理镜像必须清空")
    }

    /// V7：外键一致 + schema 版本正确（迁移后不得有孤儿镜像行）。
    func testForeignKeyCheckAndSchemaVersion() {
        mirror(["A1"], ["B1", "B2"])
        XCTAssertEqual(SQLiteStore.shared.foreignKeyCheckViolations(), 0, "外键必须无违例")
        XCTAssertEqual(SQLiteStore.shared.schemaUserVersion(), 3, "user_version 应为 3（v1 表已删）")
    }

    func testDeletingParentCascadesSubagents() {
        XCTExpectFailure("T4 已知缺陷：删除父会话不级联清子代理镜像行")

        mirror(["A1"], ["B1", "B2"])
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 2)

        SQLiteStore.shared.removeDomainConversation(parentID)
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 0)

        // 父会话本身也已删除
        let all = SQLiteStore.shared.loadDomainSessions()
        XCTAssertFalse(all.contains(where: { $0.session.id == parentID }))
    }
}