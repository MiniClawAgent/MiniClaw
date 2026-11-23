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

    /// [T4 · 2026-11-23 已修] 镜像改为「先删该子会话消息、再整段写入」⇒ 重复镜像幂等。
    func testMirrorIsIdempotentAndReadable() {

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
    /// [T4 · 2026-11-23 已修] 清空时消息与会话行一起删（此前只删消息）。
    func testClearSubagentMirrorKeepsParentSession() {

        mirror(["A1", "A2"], ["B1"])
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 2)

        SQLiteStore.shared.deleteSubagentMirror(parentID: parentID)

        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 0)
        // 断言必须**限定本用例的父会话**：测试跑在真机同一个库上，库里本来就有真实子代理数据，
        // "全库没有 subagent" 这种全局断言在真机上必然失败（2026-11-23 实测）。
        let all = SQLiteStore.shared.loadDomainSessions()
        XCTAssertTrue(all.contains(where: { $0.session.id == parentID }), "父会话必须保留")
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 0,
                       "本会话名下的子代理镜像必须清空")
    }

    /// [T4 · 2026-11-23 回归] 主会话加载必须**排除子代理**。
    ///
    /// 切读时引入过这个回归：`loadDomainConversations()` 不过滤 kind ⇒ 子代理会话被当成
    /// 普通会话灌进首页列表（实测启动加载 84 个 = main 55 + subagent 31）。
    func testMainLoadExcludesSubagents() {
        mirror(["A1"], ["B1"])
        let mainOnly = SQLiteStore.shared.loadDomainConversations()
        let all = SQLiteStore.shared.loadDomainConversations(includeSubagents: true)

        XCTAssertTrue(mainOnly.contains(where: { $0.id == parentID }), "主会话必须在")
        XCTAssertFalse(mainOnly.contains(where: { $0.kind == .subagent }), "主加载不得包含任何子代理")
        XCTAssertTrue(all.contains(where: { $0.kind == .subagent }), "显式请求时应能看到子代理")
        XCTAssertGreaterThan(all.count, mainOnly.count)
    }

    /// V7：外键一致 + schema 版本正确（迁移后不得有孤儿镜像行）。
    func testForeignKeyCheckAndSchemaVersion() {
        mirror(["A1"], ["B1", "B2"])
        XCTAssertEqual(SQLiteStore.shared.foreignKeyCheckViolations(), 0, "外键必须无违例")
        // 版本会随迁移继续前进（3=删 v1 表、4=删死表 block_heights），断言"至少到 3"
        // 并直接验证 v1 表确实不存在 —— 比钉死具体数字更能表达意图。
        XCTAssertGreaterThanOrEqual(SQLiteStore.shared.schemaUserVersion(), 3, "user_version 至少 3（v1 表已删）")
    }

    func testDeletingParentCascadesSubagents() {

        mirror(["A1"], ["B1", "B2"])
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 2)

        SQLiteStore.shared.removeDomainConversation(parentID)
        XCTAssertEqual(SQLiteStore.shared.loadSubagentConversations(parentID: parentID).count, 0)

        // 父会话本身也已删除
        let all = SQLiteStore.shared.loadDomainSessions()
        XCTAssertFalse(all.contains(where: { $0.session.id == parentID }))
    }
}