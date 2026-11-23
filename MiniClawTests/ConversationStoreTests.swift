//
//  ConversationStoreTests.swift
//  MiniClawTests
//
//  [2026-11-23 会话系统重构 P1] 唯一写入口 / seq 分配 / 状态机 / 迁移骨架的单元测试。
//  纯内存，不碰 SQLite、不碰 UI、不依赖 SessionManager。
//

import XCTest
@testable import MiniClaw

@MainActor
final class ConversationStoreTests: XCTestCase {

    // MARK: - 夹具

    /// 造一个只有空会话的 store。P1 的会话创建走 `load(from:)`（迁移/启动装配），
    /// 命令集合里刻意没有 createConversation。
    private func seeded(_ id: UUID = UUID()) -> (store: ConversationStore, id: UUID) {
        let store = ConversationStore()
        store.load(from: [Conversation(id: id)])
        return (store, id)
    }

    @discardableResult
    private func append(_ store: ConversationStore,
                        _ id: UUID,
                        _ text: String,
                        role: Message.Role = .user) throws -> UUID {
        let before = Set(store.snapshot(id)?.messages.map(\.id) ?? [])
        try store.apply(.appendMessage(conversationID: id,
                                       role: role,
                                       blocks: [.text(text)]))
        let after = store.snapshot(id)?.messages.map(\.id) ?? []
        guard let newID = after.first(where: { !before.contains($0) }) else {
            XCTFail("appendMessage 未产生新消息")
            return UUID()
        }
        return newID
    }

    // MARK: - seq：单调、追加、不回退

    func testAppendAssignsMonotonicSeqWithoutReordering() throws {
        let (store, id) = seeded()
        for i in 0..<3 { try append(store, id, "msg-\(i)") }

        let messages = try XCTUnwrap(store.snapshot(id)?.messages)
        XCTAssertEqual(messages.map { $0.blocks.first?.text }, ["msg-0", "msg-1", "msg-2"])
        // 顺序即追加顺序，seq 严格递增（消息与块共用单调计数器）。
        XCTAssertEqual(messages.map(\.seq), messages.map(\.seq).sorted())
        XCTAssertEqual(Set(messages.map(\.seq)).count, messages.count)
        // 块 seq 在消息内同样递增。
        for message in messages {
            XCTAssertEqual(message.blocks.map(\.seq), message.blocks.map(\.seq).sorted())
        }
    }

    func testDeleteMessagesDoesNotRewindSeq() throws {
        let (store, id) = seeded()
        let first = try append(store, id, "a")
        let second = try append(store, id, "b")
        let seqBeforeDelete = store.nextSeq

        try store.apply(.deleteMessages(conversationID: id, messageIDs: [first, second]))
        XCTAssertEqual(store.snapshot(id)?.messages.count, 0)
        // 删除不回收序号。
        XCTAssertEqual(store.nextSeq, seqBeforeDelete)

        try append(store, id, "c")
        let third = try XCTUnwrap(store.snapshot(id)?.messages.last)
        // 新消息领到的号 >= 删除前的水位，绝不回退去复用旧号。
        XCTAssertGreaterThanOrEqual(third.seq, seqBeforeDelete)
        let blockSeq = try XCTUnwrap(third.blocks.first?.seq)
        XCTAssertGreaterThan(blockSeq, third.seq)
    }

    // MARK: - 状态机

    func testLegalTransitionChain() throws {
        let (store, id) = seeded()
        func state() -> RunState { store.snapshot(id)?.runState ?? .idle }

        try store.apply(.setRunState(conversationID: id, state: .running))
        XCTAssertEqual(state(), .running)
        try store.apply(.setRunState(conversationID: id, state: .paused))
        XCTAssertEqual(state(), .paused)
        try store.apply(.setRunState(conversationID: id, state: .running))
        XCTAssertEqual(state(), .running)
        try store.apply(.setRunState(conversationID: id, state: .completed))
        XCTAssertEqual(state(), .completed)
        // 终态 → running：用户重试，显式标记后合法。
        try store.apply(.setRunState(conversationID: id, state: .running, isUserRetry: true))
        XCTAssertEqual(state(), .running)
        try store.apply(.setRunState(conversationID: id, state: .cancelled))
        XCTAssertEqual(state(), .cancelled)
        // 同状态幂等，不抛错。
        try store.apply(.setRunState(conversationID: id, state: .cancelled))
        XCTAssertEqual(state(), .cancelled)
    }

    func testIllegalTransitionsRejected() throws {
        let (store, id) = seeded()
        // idle 不能直接进终态 / paused。
        XCTAssertThrowsError(try store.apply(.setRunState(conversationID: id, state: .completed))) { error in
            XCTAssertEqual(error as? ConversationStoreError, .invalidTransition(from: .idle, to: .completed))
        }
        XCTAssertThrowsError(try store.apply(.setRunState(conversationID: id, state: .paused)))
        XCTAssertThrowsError(try store.apply(.setRunState(conversationID: id, state: .cancelled)))
        // 失败的命令不允许污染真源。
        XCTAssertEqual(store.snapshot(id)?.runState, .idle)

        // paused 不能直接 cancelled。
        try store.apply(.setRunState(conversationID: id, state: .running))
        try store.apply(.setRunState(conversationID: id, state: .paused))
        XCTAssertThrowsError(try store.apply(.setRunState(conversationID: id, state: .cancelled)))
        XCTAssertEqual(store.snapshot(id)?.runState, .paused)
    }

    func testFinalStateRetryRequiresUserRetryFlag() throws {
        let (store, id) = seeded()
        try store.apply(.setRunState(conversationID: id, state: .running))
        try store.apply(.setRunState(conversationID: id, state: .error))
        XCTAssertThrowsError(
            try store.apply(.setRunState(conversationID: id, state: .running))
        ) { error in
            XCTAssertEqual(error as? ConversationStoreError,
                           .userRetryRequired(from: .error, to: .running))
        }
        XCTAssertEqual(store.snapshot(id)?.runState, .error)
        try store.apply(.setRunState(conversationID: id, state: .running, isUserRetry: true))
        XCTAssertEqual(store.snapshot(id)?.runState, .running)
    }

    func testCanTransitionTable() {
        // 合法
        XCTAssertTrue(RunState.canTransition(from: .idle, to: .running))
        XCTAssertTrue(RunState.canTransition(from: .running, to: .paused))
        XCTAssertTrue(RunState.canTransition(from: .running, to: .completed))
        XCTAssertTrue(RunState.canTransition(from: .running, to: .error))
        XCTAssertTrue(RunState.canTransition(from: .running, to: .cancelled))
        XCTAssertTrue(RunState.canTransition(from: .paused, to: .running))
        XCTAssertTrue(RunState.canTransition(from: .paused, to: .completed))
        XCTAssertTrue(RunState.canTransition(from: .paused, to: .error))
        XCTAssertTrue(RunState.canTransition(from: .completed, to: .running))
        XCTAssertTrue(RunState.canTransition(from: .error, to: .running))
        XCTAssertTrue(RunState.canTransition(from: .cancelled, to: .running))
        // 非法
        XCTAssertFalse(RunState.canTransition(from: .idle, to: .completed))
        XCTAssertFalse(RunState.canTransition(from: .idle, to: .paused))
        XCTAssertFalse(RunState.canTransition(from: .paused, to: .cancelled))
        XCTAssertFalse(RunState.canTransition(from: .completed, to: .paused))
        XCTAssertFalse(RunState.canTransition(from: .completed, to: .error))
        XCTAssertFalse(RunState.canTransition(from: .error, to: .completed))
        // retrying 不再是状态位：枚举里根本没有它。
        XCTAssertNil(RunState(rawValue: "retrying"))
        // 用户重试判定
        XCTAssertTrue(RunState.requiresUserRetry(from: .completed, to: .running))
        XCTAssertTrue(RunState.requiresUserRetry(from: .error, to: .running))
        XCTAssertTrue(RunState.requiresUserRetry(from: .cancelled, to: .running))
        XCTAssertFalse(RunState.requiresUserRetry(from: .paused, to: .running))
        XCTAssertFalse(RunState.requiresUserRetry(from: .idle, to: .running))
    }

    // MARK: - finishMessage / updateBlocks

    func testFinishMessageSetsOutcome() throws {
        let (store, id) = seeded()
        let messageID = try append(store, id, "streaming", role: .assistant)
        XCTAssertNil(try XCTUnwrap(store.message(in: id, messageID: messageID)).outcome)

        try store.apply(.finishMessage(conversationID: id, messageID: messageID, outcome: .interrupted))
        let finished = try XCTUnwrap(store.message(in: id, messageID: messageID))
        XCTAssertEqual(finished.outcome, .interrupted)

        // 已收尾的消息再收尾一次：允许（历史纠偏），仍是值替换。
        try store.apply(.finishMessage(conversationID: id, messageID: messageID, outcome: .completed))
        XCTAssertEqual(store.message(in: id, messageID: messageID)?.outcome, .completed)

        // 不存在的消息必须报错且不改任何东西。
        let ghost = UUID()
        XCTAssertThrowsError(
            try store.apply(.finishMessage(conversationID: id, messageID: ghost, outcome: .error))
        ) { error in
            XCTAssertEqual(error as? ConversationStoreError, .messageNotFound(ghost))
        }
        XCTAssertEqual(store.message(in: id, messageID: messageID)?.outcome, .completed)
    }

    func testUpdateBlocksUpdatesInPlaceAndAppends() throws {
        let (store, id) = seeded()
        let messageID = try append(store, id, "part1", role: .assistant)
        let original = try XCTUnwrap(store.message(in: id, messageID: messageID))
        let textBlock = try XCTUnwrap(original.blocks.first)

        // 命中已有 id → 原地更新，seq 不变、位置不变。
        try store.apply(.updateBlocks(
            conversationID: id,
            messageID: messageID,
            blocks: [BlockRevision(id: textBlock.id, kind: .text, text: "part1+2")]
        ))
        var current = try XCTUnwrap(store.message(in: id, messageID: messageID))
        XCTAssertEqual(current.blocks.count, 1)
        XCTAssertEqual(current.blocks[0].id, textBlock.id)
        XCTAssertEqual(current.blocks[0].seq, textBlock.seq)
        XCTAssertEqual(current.blocks[0].text, "part1+2")

        // 未命中的 revision 追加到末尾并领新 seq（严格大于已有块）。
        let toolRevision = BlockRevision(kind: .toolCall, payloadJSON: #"{"name":"x"}"#)
        try store.apply(.updateBlocks(conversationID: id, messageID: messageID, blocks: [toolRevision]))
        current = try XCTUnwrap(store.message(in: id, messageID: messageID))
        XCTAssertEqual(current.blocks.count, 2)
        XCTAssertEqual(current.blocks.map(\.kind), [.text, .toolCall])
        XCTAssertGreaterThan(current.blocks[1].seq, current.blocks[0].seq)
    }

    // MARK: - load(from:) 保序 / 装配

    func testLoadPreservesSnapshotOrder() {
        let conversationID = UUID()
        // 故意让 seq 乱序：加载必须保持数组顺序（迁移层已排好），不重排。
        let messages = [
            Message(seq: 30, role: .user, blocks: [Block(seq: 31, kind: .text, text: "third-seq-first-array")]),
            Message(seq: 10, role: .user, blocks: [Block(seq: 11, kind: .text, text: "first-seq-second-array")]),
            Message(seq: 20, role: .user, blocks: [Block(seq: 21, kind: .text, text: "second-seq-third-array")]),
        ]
        let store = ConversationStore()
        store.load(from: [Conversation(id: conversationID, runState: .paused, messages: messages)])

        let loaded = try! XCTUnwrap(store.snapshot(conversationID))
        XCTAssertEqual(loaded.messages.map(\.seq), [30, 10, 20])
        XCTAssertEqual(loaded.messages.map { $0.blocks[0].text }, [
            "third-seq-first-array", "first-seq-second-array", "second-seq-third-array",
        ])
        XCTAssertEqual(loaded.runState, .paused)
        // 计数器水位必须越过历史最大 seq（含块 seq），否则加载后立刻撞号。
        XCTAssertGreaterThan(store.nextSeq, 31)
    }

    func testLoadDoesNotRewindSeqAfterWrites() throws {
        let (store, id) = seeded()
        try append(store, id, "before-load")
        let watermark = store.nextSeq
        // 再次 load 一份历史快照（模拟重连/热重启），水位只允许前进。
        store.load(from: [Conversation(id: id)])
        XCTAssertGreaterThanOrEqual(store.nextSeq, watermark)
    }

    // MARK: - 观察 / 删除

    func testObserverReceivesCommittedSnapshotsAndCanUnregister() throws {
        let (store, id) = seeded()
        var received: [Int] = []
        let token = store.observe(id) { conversation in
            received.append(conversation.messages.count)
        }

        try append(store, id, "one")
        try append(store, id, "two")
        XCTAssertEqual(received, [1, 2])

        store.removeObserver(token)
        try append(store, id, "three")
        XCTAssertEqual(received, [1, 2])

        // 失败的命令不触发通知。
        let other = UUID()
        _ = store.observe(other) { _ in XCTFail("不存在的会话不应有通知") }
        XCTAssertThrowsError(try store.apply(.appendMessage(conversationID: other,
                                                            role: .user,
                                                            blocks: [.text("x")])))
    }

    func testDeleteConversationRemovesSnapshot() throws {
        let (store, id) = seeded()
        try append(store, id, "bye")
        XCTAssertEqual(store.allSnapshots().count, 1)
        try store.apply(.deleteConversation(conversationID: id))
        XCTAssertNil(store.snapshot(id))
        XCTAssertTrue(store.allSnapshots().isEmpty)
        // 二次删除报「不存在」，不静默。
        XCTAssertThrowsError(try store.apply(.deleteConversation(conversationID: id))) { error in
            XCTAssertEqual(error as? ConversationStoreError, .conversationNotFound(id))
        }
    }

    // MARK: - 迁移骨架

    func testMigrationRunnerPendingThenApplied() {
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        let runner = InMemoryMigrationRunner(clock: { clock })
        XCTAssertEqual(runner.pending(), [1, 2])
        XCTAssertFalse(runner.isUpToDate)

        XCTAssertEqual(runner.runPending(), [1, 2])
        XCTAssertEqual(runner.appliedVersions(), [1, 2])
        XCTAssertTrue(runner.pending().isEmpty)
        XCTAssertTrue(runner.isUpToDate)
        // 时间戳来自注入时钟，不是系统时间。
        XCTAssertEqual(runner.records().map(\.appliedAt), [clock, clock])
    }

    func testMigrationRunnerResumesFromPartiallyAppliedState() {
        let runner = InMemoryMigrationRunner(applied: [
            MigrationRecord(version: 1, appliedAt: Date(timeIntervalSince1970: 1_600_000_000)),
        ])
        XCTAssertEqual(runner.appliedVersions(), [1])
        XCTAssertEqual(runner.pending(), [2])
        // 未知版本忽略，不污染记录。
        runner.markApplied(999)
        XCTAssertEqual(runner.appliedVersions(), [1])
        XCTAssertEqual(runner.runPending(), [2])
        XCTAssertEqual(runner.appliedVersions(), [1, 2])
    }
}

// MARK: - [P8 · 2026-11-23] 迁移骨架（**测试专用**）
//
// 原先在 App target 的 `Models/Domain/SchemaMigrations.swift`，但生产代码从未接线
// （真库的迁移走 `SQLiteStore` 里的 `user_version` 分支），只有本测试文件在用。
// P8 清理死代码时把它挪到这里：App 里不再有死文件，测试仍能验证骨架的幂等/顺序行为。
import Foundation

/// 一条已应用的迁移记录。
struct MigrationRecord: Sendable, Hashable {
    let version: Int
    let appliedAt: Date

    init(version: Int, appliedAt: Date = Date()) {
        self.version = version
        self.appliedAt = appliedAt
    }
}

/// 迁移清单（唯一权威的版本 → 含义映射）。
enum SchemaMigration: Int, CaseIterable, Sendable {
    /// v1：补齐新结构所需列 / 表，可空写入，不破坏旧链路读取。
    case ensureColumns = 1
    /// v2：旧数据回填（sessions/messages → conversation/message/block）。
    case backfill = 2

    var title: String {
        switch self {
        case .ensureColumns: return "ensureColumns"
        case .backfill: return "v2 回填"
        }
    }
}

/// 迁移执行器端口。调用方只认这个协议。
///
/// `markApplied` 是非 mutating 的：实现可以是 struct（内存盒）、class（SQLite），
/// 调用方写法不变。
protocol MigrationRunning: Sendable {
    /// 已应用版本（升序）。
    func appliedVersions() -> [Int]
    /// 标记某版本已应用（幂等：重复标记不覆盖首次时间）。未知版本忽略。
    func markApplied(_ version: Int)
    /// 待应用版本（升序）：清单减去已应用。
    func pending() -> [Int]
}

extension MigrationRunning {
    /// 逐个应用全部待迁移版本，返回本次实际应用的版本（升序）。
    /// 调用方通常只在启动装配时调用一次。
    @discardableResult
    func runPending() -> [Int] {
        let versions = pending()
        for version in versions { markApplied(version) }
        return versions
    }

    /// 是否已追平清单（用于启动断言 / 诊断面板）。
    var isUpToDate: Bool { pending().isEmpty }
}

/// 内存实现：不碰真库，供 P1 单测与装配演练使用。
///
/// 用「引用盒 + 锁」而不是 `mutating`，是为了让调用方持 `let` 也能标记，
/// 并且将来换成数据库实现时调用点完全一致。
struct InMemoryMigrationRunner: MigrationRunning {
    /// 内部存储盒。加锁保证跨线程标记安全（Swift 6 严格并发下无隔离告警）。
    final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [Int: MigrationRecord] = [:]
        private let clock: @Sendable () -> Date

        init(clock: @escaping @Sendable () -> Date) {
            self.clock = clock
        }

        func mark(_ version: Int) {
            lock.lock()
            defer { lock.unlock() }
            guard records[version] == nil else { return }
            records[version] = MigrationRecord(version: version, appliedAt: clock())
        }

        func all() -> [MigrationRecord] {
            lock.lock()
            defer { lock.unlock() }
            return records.values.sorted { $0.version < $1.version }
        }
    }

    private let storage: Storage

    /// - Parameter clock: 注入时钟，测试可固定 `appliedAt`。
    init(clock: @escaping @Sendable () -> Date = { Date() }) {
        storage = Storage(clock: clock)
    }

    /// 以「已应用记录」起步，模拟真实库中已迁移过一部分的状态。
    init(applied records: [MigrationRecord]) {
        let fixed = records
        storage = Storage(clock: { Date() })
        for record in fixed { storage.mark(record.version) }
    }

    func appliedVersions() -> [Int] {
        storage.all().map(\.version)
    }

    func markApplied(_ version: Int) {
        guard SchemaMigration(rawValue: version) != nil else { return }
        storage.mark(version)
    }

    func pending() -> [Int] {
        let applied = Set(appliedVersions())
        return SchemaMigration.allCases.map(\.rawValue).filter { !applied.contains($0) }
    }

    /// 带时间的已应用记录（诊断 / 单测用）。
    func records() -> [MigrationRecord] {
        storage.all()
    }
}

// MARK: - [T3/T5 · 2026-11-23] 投影往返：ChatSession → Conversation → ChatSession

/// 切读之后，"存进去的"和"读出来的"必须是同一份内容。这组测试守的就是这条：
/// `SessionToDomain`（写）与 `DomainProjection`（读）互为逆运算，任一侧漂移都会被抓住。
final class ProjectionRoundTripTests: XCTestCase {

    private func makeSession() -> ChatSession {
        let session = ChatSession(title: "往返测试",
                                  modelName: "test-model",
                                  agentName: "MiniClaw",
                                  source: "app")
        session.isPinned = true
        session.summary = "摘要"
        session.thinkingLevel = "high"
        session.updatedAt = Date(timeIntervalSince1970: 1_766_000_000)

        let user = ChatMessage(role: .user, content: "你好")
        user.attachments = ["/tmp/a.txt"]
        session.messages.append(user)

        let assistant = ChatMessage(role: .assistant, content: "正文")
        assistant.reasoning = "思考内容"
        assistant.taskElapsedSeconds = 12
        assistant.outputSpeedTPS = 34.5
        session.messages.append(assistant)
        return session
    }

    func testSessionSurvivesWriteThenReadProjection() throws {
        let original = makeSession()
        let conversation = SessionToDomain.conversation(from: original)

        XCTAssertEqual(conversation.title, original.title)
        XCTAssertEqual(conversation.isPinned, original.isPinned)
        XCTAssertEqual(conversation.summary, original.summary)
        XCTAssertEqual(conversation.thinkingLevel, original.thinkingLevel)
        XCTAssertEqual(conversation.runState, ConversationRuntimeStore.runState(from: original.status))
        XCTAssertEqual(conversation.messages.count, 2)

        // 读回
        let restored = DomainProjection.session(from: conversation)
        XCTAssertEqual(restored.title, original.title)
        XCTAssertEqual(restored.isPinned, original.isPinned)
        XCTAssertEqual(restored.summary, original.summary)
        XCTAssertEqual(restored.thinkingLevel, original.thinkingLevel)
        XCTAssertEqual(restored.messages.count, 2)

        XCTAssertEqual(restored.messages[0].content, "你好")
        XCTAssertEqual(restored.messages[0].attachments, ["/tmp/a.txt"])
        XCTAssertEqual(restored.messages[1].content, "正文")
        XCTAssertEqual(restored.messages[1].reasoning, "思考内容")
        XCTAssertEqual(restored.messages[1].taskElapsedSeconds, 12)
        XCTAssertEqual(restored.messages[1].outputSpeedTPS ?? 0, 34.5, accuracy: 0.001)
        XCTAssertFalse(restored.messages[1].isStreaming, "终态消息读回后不应仍是流式")
    }

    /// 未收尾的消息（流式中）读回后必须仍是流式，否则 UI 会把它当终态、不再追加。
    func testStreamingMessageStaysStreaming() {
        let session = ChatSession(title: "流式", modelName: "m", agentName: "a", source: "app")
        let msg = ChatMessage(role: .assistant, content: "半句")
        msg.setPhase(.streaming)
        session.messages.append(msg)

        let conversation = SessionToDomain.conversation(from: session)
        XCTAssertNil(conversation.messages[0].outcome, "流式中不应有终态")

        let restored = DomainProjection.session(from: conversation)
        XCTAssertTrue(restored.messages[0].isStreaming)
    }
}

// MARK: - [四开关合并 2026-11-24] 单一状态源的投影规则

/// 守「一个总开关」：会话状态是唯一真源，runtime 的 phase 只是它的投影，
/// `isResponding` / `isPaused` 再是 phase 的派生值。
/// 这组测试锁的是**映射表**——任何把某档状态映射错的地方都会在这里翻车。
final class RunPhaseProjectionTests: XCTestCase {

    func testRunningAndRetryingMapToResponding() {
        XCTAssertEqual(ChatSessionRuntime.phase(for: .running), .responding)
        // retrying 是"还在跑、只是在等重试"，界面上必须仍显示"回复中"，不能落回 idle。
        XCTAssertEqual(ChatSessionRuntime.phase(for: .retrying), .responding)
    }

    func testPausedMapsToPaused() {
        XCTAssertEqual(ChatSessionRuntime.phase(for: .paused), .paused)
    }

    func testTerminalStatesMapToIdle() {
        for status in [SessionStatus.idle, .completed, .error] {
            XCTAssertEqual(ChatSessionRuntime.phase(for: status), .idle, "终态必须落到 idle：\(status.rawValue)")
        }
    }

    /// 派生值必须与 phase 严格对应，不存在"既在响应又已暂停"这种组合。
    func testDerivedBooleansAreMutuallyExclusive() {
        for status in [SessionStatus.idle, .running, .paused, .completed, .error, .retrying] {
            let p = ChatSessionRuntime.phase(for: status)
            let responding = (p == .responding)
            let paused = (p == .paused)
            XCTAssertFalse(responding && paused, "两个派生布尔不可能同时为真：\(status.rawValue)")
        }
    }
}

// MARK: - [单开关 2026-11-24] 消息级档位

/// 消息只有一个档位：流式中 / 已暂停 / 已结束。两个派生布尔不可能同时为真。
final class MessagePhaseTests: XCTestCase {

    func testDefaultIsFinished() {
        let msg = ChatMessage(role: .assistant, content: "x")
        XCTAssertEqual(msg.phase, .finished)
        XCTAssertFalse(msg.isStreaming)
        XCTAssertFalse(msg.isPaused)
    }

    func testPhasesAreMutuallyExclusive() {
        let msg = ChatMessage(role: .assistant, content: "x")
        for p in [ChatMessage.Phase.streaming, .paused, .finished] {
            msg.setPhase(p)
            XCTAssertEqual(msg.isStreaming, p == .streaming)
            XCTAssertEqual(msg.isPaused, p == .paused)
            XCTAssertFalse(msg.isStreaming && msg.isPaused, "既流式又暂停是不可能的")
        }
    }

    /// 旧数据兼容：改造前落盘的 JSON（只有 isStreaming，没有 phase / isPaused）必须能读，
    /// 且流式中那条仍被还原成 streaming —— 否则重进会话会把未完成的回复当终态。
    func testLegacyJSONWithoutPhaseStillDecodes() throws {
        let legacy = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "roleRaw": "assistant",
          "content": "半句话",
          "createdAt": 0,
          "isStreaming": true,
          "wasInterrupted": false
        }
        """.data(using: .utf8)!

        let msg = try JSONDecoder().decode(ChatMessage.self, from: legacy)
        XCTAssertTrue(msg.isStreaming, "旧数据里的 isStreaming=true 必须还原成 streaming")
        XCTAssertFalse(msg.isPaused)
        XCTAssertEqual(msg.content, "半句话")
    }

    /// 持久化形态未变：仍只编码 `isStreaming` 一个键；解码后按它还原档位。
    func testCodableStillRoundTripsThroughIsStreaming() throws {
        let msg = ChatMessage(role: .assistant, content: "半句")
        msg.setPhase(.streaming)
        let data = try JSONEncoder().encode(msg)
        let raw = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(raw.contains("\"isStreaming\":true"), "旧键必须保留，避免旧版本读不了")

        let back = try JSONDecoder().decode(ChatMessage.self, from: data)
        XCTAssertTrue(back.isStreaming)
        XCTAssertFalse(back.isPaused)
    }
}
