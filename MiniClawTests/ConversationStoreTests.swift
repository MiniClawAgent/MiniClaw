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