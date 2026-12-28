import XCTest
@testable import MiniClaw

final class MCLRemoteSessionDTOTests: XCTestCase {
    func testHistoryPageDecodesDisplaySafeDTO() throws {
        let json = """
        {
          "sessionId": "s-1",
          "messages": [
            {
              "id": "u1", "seq": 1, "role": "user", "text": "你好",
              "reasoning": [], "tools": [], "createdAt": 1796399252229
            },
            {
              "id": "a2", "seq": 2, "role": "assistant", "text": "完成了",
              "reasoning": ["先看看"], "createdAt": 1796399252329,
              "tools": [{
                "id": "call-1", "callID": "call-1", "name": "read_file",
                "arguments": "{\\"path\\":\\"README.md\\"}",
                "resultText": "ok", "success": true
              }]
            }
          ],
          "cursor": 2,
          "hasMore": true,
          "state": {"active": true, "running": false, "pendingInput": ["question"]}
        }
        """
        let page = try JSONDecoder().decode(MCLHistoryPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.sessionId, "s-1")
        XCTAssertEqual(page.messages.map(\.id), ["u1", "a2"])
        XCTAssertEqual(page.messages[1].reasoning, ["先看看"])
        XCTAssertEqual(page.messages[1].tools.first?.callID, "call-1")
        XCTAssertTrue(page.messages[1].tools.first?.success == true)
        XCTAssertNil(page.messages[1].tools.first?.pending)
        XCTAssertEqual(page.cursor, 2)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.state?.pendingInput, ["question"])
    }

    func testFollowFrameDecodeAndUnknownFieldsAreTolerated() throws {
        let frame = try MCLSessionFollowFrame.decode(from: .object([
            "type": .string("delta"),
            "kind": .string("reasoning"),
            "text": .string("想一想"),
            "unknownFutureField": .object(["ignored": .bool(true)]),
        ]))
        XCTAssertEqual(frame.type, "delta")
        XCTAssertEqual(frame.kind, "reasoning")
        XCTAssertEqual(frame.text, "想一想")

        let snapshot = try MCLSessionFollowFrame.decode(from: .object([
            "type": .string("snapshot"),
            "cursor": .number(7),
            "hasMore": .bool(false),
            "messages": .array([]),
        ]))
        XCTAssertEqual(snapshot.cursor, 7)
        XCTAssertEqual(snapshot.hasMore, false)
        XCTAssertEqual(snapshot.messages?.count, 0)
    }

    func testLatestHistoryOmittedFieldsDefaultInDecodedDTO() throws {
        let json = """
        {"sessionId":"s-2","messages":[],"cursor":null,"hasMore":false}
        """
        let page = try JSONDecoder().decode(MCLHistoryPage.self, from: Data(json.utf8))
        XCTAssertNil(page.cursor)
        XCTAssertNil(page.state)
        XCTAssertTrue(page.messages.isEmpty)
    }

    func testPendingInteractionsDecodeApprovalAndQuestionPayloads() throws {
        let json = """
        {
          "approvals": [{
            "id": "approval-1", "sessionId": "s-1", "toolName": "shell_execute",
            "callId": "tool-1", "reason": "needs permission",
            "displayReason": {"en": "Run this command?", "zh-Hans": "运行这个命令？"},
            "expiresAt": 1796400000000
          }],
          "questions": [{
            "id": "question-1", "sessionId": "s-1", "expiresAt": 1796400000000,
            "questions": [
              {"id": "q1", "header": "Plan", "question": "Which option?", "detail": "Choose",
               "options": [{"label": "A", "description": "first"}, {"label": "B"}]},
              {"id": "q2", "question": "Pick many", "multiSelect": true,
               "options": [{"label": "X"}, {"label": "Y"}]}
            ]
          }]
        }
        """
        let pending = try JSONDecoder().decode(MCLPendingInteractions.self, from: Data(json.utf8))
        XCTAssertEqual(pending.approvals.count, 1)
        XCTAssertEqual(pending.approvals[0].toolName, "shell_execute")
        XCTAssertEqual(pending.approvals[0].callId, "tool-1")
        XCTAssertEqual(pending.approvals[0].displayReason?["zh-Hans"], "运行这个命令？")
        XCTAssertEqual(pending.questions.count, 1)
        XCTAssertEqual(pending.questions[0].questions.map(\.id), ["q1", "q2"])
        XCTAssertEqual(pending.questions[0].questions[0].options?.map(\.label), ["A", "B"])
        XCTAssertTrue(pending.questions[0].questions[1].multiSelect == true)
        XCTAssertEqual(MCLRemoteSessionSupport.localizedDisplayReason(["en": "English", "zh-Hans": "中文"]),
                       Locale.current.language.languageCode?.identifier == "zh" ? "中文" : "English")
    }

    func testWorkspaceFilterDiagnosticsDecodeIntoSnapshot() throws {
        let json = """
        {
          "schemaVersion": 1, "generatedAt": "2026-12-28T02:00:00Z",
          "localName": "MacBook-Air- DeepSeek Harness", "harnessName": "DeepSeek Harness",
          "agentName": "DeepSeek", "deviceName": "MacBook Air",
          "workspaces": [{
            "workspaceId": "ws-1", "name": "MiniClawDevelopment", "sessions": [],
            "hiddenCount": 18, "hiddenReasons": {"archived": 14, "forked": 4}
          }],
          "ungroupedSessions": []
        }
        """
        let dto = try JSONDecoder().decode(MCLDSHSnapshotDTO.self, from: Data(json.utf8))
        let snapshot = try dto.makeSnapshot(hostID: "host-1", modelName: "—")
        XCTAssertEqual(snapshot.agentName, "DeepSeek")
        XCTAssertEqual(snapshot.deviceName, "MacBook Air")
        XCTAssertEqual(snapshot.workspaces[0].hiddenCount, 18)
        XCTAssertEqual(snapshot.workspaces[0].hiddenReasons?["archived"], 14)
        XCTAssertEqual(snapshot.workspaces[0].hiddenReasons?["forked"], 4)
    }
}

final class MCLRemoteSessionSupportTests: XCTestCase {
    func testStableUUIDIsDeterministicAndUsesUUIDv5Layout() {
        let a = MCLRemoteSessionSupport.stableUUID("host|session|message")
        let b = MCLRemoteSessionSupport.stableUUID("host|session|message")
        let c = MCLRemoteSessionSupport.stableUUID("host|session|other")
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        let bytes = withUnsafeBytes(of: a.uuid) { Array($0) }
        XCTAssertEqual(bytes[6] & 0xF0, 0x50)
        XCTAssertEqual(bytes[8] & 0xC0, 0x80)
    }

    func testHistoryMessageMapsToChatMessageWithoutMutatingHistory() {
        let dto = MCLHistoryMessage(
            id: "a-2", seq: 2, role: "assistant", text: "最终答复",
            reasoning: ["第一步", "第二步"],
            tools: [MCLHistoryTool(
                id: "call-1", callID: "call-1", name: "read_file",
                arguments: "{\"path\":\"README.md\"}", resultText: "ok", success: true, pending: false
            )],
            createdAt: 1_000
        )
        let first = MCLRemoteSessionSupport.chatMessage(from: dto, hostID: "host-1", sessionID: "s-1")
        let second = MCLRemoteSessionSupport.chatMessage(from: dto, hostID: "host-1", sessionID: "s-1")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.role, .assistant)
        XCTAssertEqual(first.content, "最终答复")
        XCTAssertEqual(first.phase, .finished)
        XCTAssertEqual(first.createdAt.timeIntervalSince1970, 1, accuracy: 0.001)
        XCTAssertEqual(first.reasoningSegments.map(\.text), ["第一步", "第二步"])
        XCTAssertEqual(first.toolCalls.count, 1)
        XCTAssertEqual(first.toolCalls[0].name, "read_file")
        XCTAssertEqual(first.toolCalls[0].callID, "call-1")
        XCTAssertEqual(first.toolCalls[0].resultText, "ok")
        XCTAssertTrue(first.toolCalls[0].success)
        XCTAssertFalse(first.toolCalls[0].isRunning)
        XCTAssertEqual(first.reasoningSegments[0].position, 0)

        let otherHost = MCLRemoteSessionSupport.chatMessage(from: dto, hostID: "host-2", sessionID: "s-1")
        XCTAssertNotEqual(first.id, otherHost.id)
    }

    func testUserMessageMappingUsesUserRole() {
        let dto = MCLHistoryMessage(
            id: "u-1", seq: 1, role: "user", text: "手机发来的消息",
            reasoning: [], tools: [], createdAt: nil
        )
        let chat = MCLRemoteSessionSupport.chatMessage(from: dto, hostID: "host-1", sessionID: "s-1")
        XCTAssertEqual(chat.role, .user)
        XCTAssertEqual(chat.content, "手机发来的消息")
        XCTAssertTrue(chat.reasoningSegments.isEmpty)
        XCTAssertTrue(chat.toolCalls.isEmpty)
    }

    func testPendingToolMapsToRunningToolEvent() {
        let dto = MCLHistoryMessage(
            id: "process-1-2", seq: 2, role: "assistant", text: "",
            reasoning: ["思考"], tools: [MCLHistoryTool(
                id: "call-running", callID: "call-running", name: "context:runtime-context",
                arguments: "{\"kind\":\"runtime-context\"}", resultText: "", success: false, pending: true
            )], createdAt: 2_000
        )
        let chat = MCLRemoteSessionSupport.chatMessage(from: dto, hostID: "host-1", sessionID: "s-1")
        XCTAssertEqual(chat.toolCalls.count, 1)
        XCTAssertTrue(chat.toolCalls[0].isRunning)
        XCTAssertFalse(chat.toolCalls[0].success)
        XCTAssertEqual(chat.reasoningSegments.map(\.text), ["思考"])
        XCTAssertTrue(chat.suppressesStatusIndicator)
        XCTAssertEqual(chat.headerNameOverride, "Agent")
    }

    func testTurnUsageModelAndFinishTimeMapToReplyDetailsAndAgentIdentity() {
        let dto = MCLHistoryMessage(
            id: "assistant-7", seq: 7, role: "assistant", text: "最终答复",
            reasoning: [], tools: [], createdAt: 1_009,
            usage: MCLTurnUsage(
                uncachedInputTokens: 2_296, outputTokens: 795, totalTokens: 558_611,
                cacheReadTokens: 555_520, cacheWriteTokens: 0, reasoningTokens: nil,
                routes: [MCLTurnUsageRoute(provider: "tokenrhythm", model: "deepseek-v4.1-flash-1017")]
            ),
            modelName: "tokenrhythm/deepseek-v4.1-flash-1017",
            finishedAt: 1_000,
            finalReply: true
        )
        let chat = MCLRemoteSessionSupport.chatMessage(
            from: dto, hostID: "host-1", sessionID: "s-1", agentName: "DeepSeek"
        )
        XCTAssertEqual(chat.headerNameOverride, "DeepSeek")
        XCTAssertEqual(chat.headerAvatarOverride, "🐋")
        XCTAssertFalse(chat.suppressesStatusIndicator)
        XCTAssertEqual(chat.replyModelName, "tokenrhythm/deepseek-v4.1-flash-1017")
        XCTAssertEqual(chat.replyFinishedAt?.timeIntervalSince1970 ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(chat.replyUsage?.input, 557_816)
        XCTAssertEqual(chat.replyUsage?.cachedRead, 555_520)
        XCTAssertEqual(chat.replyUsage?.uncachedInput, 2_296)
        XCTAssertEqual(chat.replyUsage?.output, 795)
        XCTAssertEqual(chat.replyUsage?.total, 558_611)
        let rows = RowProjection.rows(from: [RowSource.make(from: chat)])
        XCTAssertTrue(rows.contains { if case .remoteHeader(let name, let avatar) = $0.kind { return name == "DeepSeek" && avatar == "🐋" }; return false })
        XCTAssertTrue(rows.contains { if case .status = $0.kind { return true }; return false })
    }

    func testProcessGroupHidesStatusRowUntilClosingReply() {
        let dto = MCLHistoryMessage(
            id: "assistant-4", seq: 4, role: "assistant", text: "",
            reasoning: ["先读取文件"], tools: [], createdAt: 1_004
        )
        let chat = MCLRemoteSessionSupport.chatMessage(
            from: dto, hostID: "host-1", sessionID: "s-1", agentName: "DeepSeek"
        )
        XCTAssertTrue(chat.suppressesStatusIndicator)
        let rows = RowProjection.rows(from: [RowSource.make(from: chat)])
        XCTAssertTrue(rows.contains { if case .remoteHeader(let name, _) = $0.kind { return name == "DeepSeek" }; return false })
        XCTAssertFalse(rows.contains { if case .status = $0.kind { return true }; return false })
    }

    func testIntermediateReplyHidesStatusRow() {
        let dto = MCLHistoryMessage(
            id: "assistant-5", seq: 5, role: "assistant", text: "中间回复",
            reasoning: [], tools: [], createdAt: 1_005, finalReply: false
        )
        let chat = MCLRemoteSessionSupport.chatMessage(
            from: dto, hostID: "host-1", sessionID: "s-1", agentName: "DeepSeek"
        )
        XCTAssertTrue(chat.suppressesStatusIndicator)
        let rows = RowProjection.rows(from: [RowSource.make(from: chat)])
        XCTAssertFalse(rows.contains { if case .status = $0.kind { return true }; return false })
    }

    func testAgentDisplayNameAndAvatarDerivation() {
        XCTAssertEqual(MCLRuntimeState.displayAgentName("DeepSeek Harness"), "DeepSeek")
        XCTAssertEqual(MCLRuntimeState.displayAgentName("DeepSeek"), "DeepSeek")
        XCTAssertEqual(MCLRuntimeState.agentAvatar(forName: "DeepSeek"), "🐋")
        XCTAssertEqual(MCLRuntimeState.agentAvatar(forName: "Claude"), "✳️")
    }

    func testHostErrorsMapToLocalizedRemoteMessages() {
        let noTurn = MCLClientTransportError.serverError(
            MCLProtocolErrorPayload(code: "MCL_NO_ACTIVE_TURN", message: "no turn")
        )
        XCTAssertEqual(
            MCLRemoteSessionSupport.localizedMessage(for: noTurn),
            String(localized: "mcl_remote_no_active_turn")
        )
        XCTAssertEqual(
            MCLRemoteSessionSupport.localizedMessage(for: MCLClientTransportError.notConnected),
            String(localized: "mcl_pairing_error_not_paired")
        )
        XCTAssertEqual(
            MCLRemoteSessionSupport.localizedMessage(for: MCLClientTransportError.timedOut),
            String(localized: "mcl_pairing_error_network")
        )
        XCTAssertEqual(
            MCLRemoteSessionSupport.localizedMessage(for: MCLClientTransportError.serverError(
                MCLProtocolErrorPayload(code: "MCL_SESSION_FORBIDDEN", message: "forbidden")
            )),
            String(localized: "mcl_pairing_error_generic")
        )
        XCTAssertEqual(
            MCLRemoteSessionSupport.localizedMessage(for: MCLClientTransportError.serverError(
                MCLProtocolErrorPayload(code: "MCL_INTERACTION_EXPIRED", message: "expired")
            )),
            String(localized: "mcl_remote_interaction_expired")
        )
    }
}

@MainActor
final class MCLRemoteConversationModelTests: XCTestCase {
    private let summary = MCLSessionSummary(
        id: "s-1", title: "远程会话", relativeTime: "刚刚", isRunning: false, needsApproval: false
    )

    private func makeModel() -> MCLRemoteConversationModel {
        MCLRemoteConversationModel(hostID: "host-1", summary: summary)
    }

    private func message(_ seq: Int, role: String = "assistant",
                         text: String, reasoning: [String] = []) -> MCLHistoryMessage {
        MCLHistoryMessage(
            id: "\(role)-\(seq)", seq: seq, role: role, text: text,
            reasoning: reasoning, tools: [], createdAt: Double(1_000 + seq)
        )
    }

    private func page(_ messages: [MCLHistoryMessage], hasMore: Bool = false,
                      running: Bool = false, pendingInput: [String] = []) -> MCLHistoryPage {
        MCLHistoryPage(
            sessionId: "s-1", messages: messages, cursor: messages.compactMap(\.seq).max(),
            hasMore: hasMore,
            state: MCLSessionRunState(active: running, running: running, pendingInput: pendingInput)
        )
    }

    func testSyntheticSessionIdentityIsStableAndBusyStateIsExposed() {
        let first = makeModel()
        let second = makeModel()
        XCTAssertEqual(first.chatSession.id, second.chatSession.id)
        XCTAssertEqual(first.chatSession.id, MCLRemoteSessionSupport.stableUUID("remote-session|host-1|s-1"))
        XCTAssertEqual(first.summary, summary)
        XCTAssertEqual(first.chatSession.messages.count, 0)
        XCTAssertFalse(first.pendingApproval)
    }

    func testSummaryUpdatesKeepModelIdentityAndSessionTitle() {
        let model = makeModel()
        let next = MCLSessionSummary(
            id: "s-1", title: "新标题", relativeTime: "刚刚", isRunning: true, needsApproval: true
        )
        model.updateSummary(next)
        XCTAssertEqual(model.summary, next)
        XCTAssertEqual(model.chatSession.title, "新标题")
        model.updateSummary(MCLSessionSummary(
            id: "other", title: "别的会话", relativeTime: "刚刚", isRunning: false, needsApproval: false
        ))
        XCTAssertEqual(model.summary, next)
    }

    func testHistoryPagesMergeDedupeSortAndTrackRunningState() {
        let model = makeModel()
        model.applyHistoryPage(page(
            [message(2, role: "user", text: "问题"), message(3, text: "回答")],
            hasMore: true, running: true, pendingInput: ["approval"]
        ), replacing: true)
        XCTAssertEqual(model.messages.map(\.seq), [2, 3])
        XCTAssertTrue(model.hasMore)
        XCTAssertTrue(model.isRunning)
        XCTAssertTrue(model.pendingApproval)
        XCTAssertEqual(model.chatSession.messages.count, 2)
        let revision = model.revision

        model.applyHistoryPage(page([
            message(0, role: "user", text: "旧问题"),
            message(1, text: "旧回答"),
        ], hasMore: false), replacing: false)
        XCTAssertEqual(model.messages.map(\.seq), [0, 1, 2, 3])
        XCTAssertFalse(model.hasMore)
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.pendingApproval)
        XCTAssertGreaterThan(model.revision, revision)
        XCTAssertEqual(model.chatSession.messages.count, 4)

        // A live refresh replaces the same seq rather than duplicating it.
        model.applyHistoryPage(page([
            message(3, text: "更新的回答", reasoning: ["补充思考"]),
            message(4, role: "user", text: "继续"),
        ], hasMore: true), replacing: false)
        XCTAssertEqual(model.messages.map(\.seq), [0, 1, 2, 3, 4])
        XCTAssertEqual(model.messages.first { $0.seq == 3 }?.text, "更新的回答")
        XCTAssertEqual(model.messages.first { $0.seq == 3 }?.reasoning, ["补充思考"])
        // Once every older page has been loaded, a later snapshot must not
        // re-enable the "load older" affordance.
        XCTAssertFalse(model.hasMore)
    }

    func testFollowSnapshotAddsOlderHistoryAndDoesNotRemoveLoadedPages() {
        let model = makeModel()
        model.applyHistoryPage(page([message(4, role: "user", text: "最新")]), replacing: true)
        model.applyHistoryPage(page([message(0, role: "user", text: "最早")]), replacing: false)
        model.applyFollowFrame(MCLSessionFollowFrame(
            type: "snapshot", cursor: 5, hasMore: false,
            messages: [message(4, role: "user", text: "最新"), message(5, text: "新回复")]
        ))
        XCTAssertEqual(model.messages.map(\.seq), [0, 4, 5])
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.chatSession.messages.count, 3)
    }

    func testStreamingTextAndReasoningAreMergedThenReplacedByDurableHistory() {
        let model = makeModel()
        model.applyFollowFrame(MCLSessionFollowFrame(type: "stream_start", startedAfterSeq: 10))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "reasoning", text: "思考"))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "reasoning", text: "中"))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "text", text: "你"))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "text", text: "好"))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "unknown", text: "忽略"))
        XCTAssertEqual(model.messages.count, 0)
        XCTAssertEqual(model.chatSession.messages.count, 1)
        let live = model.chatSession.messages[0]
        XCTAssertEqual(live.content, "你好")
        XCTAssertEqual(live.reasoningSegments.map(\.text), ["思考中"])
        XCTAssertTrue(live.isStreaming)
        let liveID = live.id

        model.applyFollowFrame(MCLSessionFollowFrame(type: "stream_end", committed: true))
        // Still responding until the committed history replaces the live bubble.
        XCTAssertTrue(model.chatSession.messages[0].isStreaming)

        // The durable assistant message arrives above startedAfterSeq.
        model.applyHistoryPage(page([
            message(10, role: "user", text: "问题"),
            message(11, text: "你好"),
        ]))
        model.clearLiveIfFinalized()
        XCTAssertEqual(model.messages.map(\.seq), [10, 11])
        XCTAssertEqual(model.chatSession.messages.count, 2)
        XCTAssertFalse(model.chatSession.messages.contains { $0.id == liveID })
        XCTAssertEqual(model.chatSession.messages.last?.content, "你好")
        XCTAssertEqual(model.chatSession.messages.last?.phase, .finished)
    }

    func testAbandonedStreamIsClearedImmediately() {
        let model = makeModel()
        model.applyFollowFrame(MCLSessionFollowFrame(type: "stream_start", startedAfterSeq: 0))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "text", text: "半句话"))
        XCTAssertEqual(model.chatSession.messages.count, 1)
        model.applyFollowFrame(MCLSessionFollowFrame(type: "stream_end", committed: false))
        XCTAssertTrue(model.chatSession.messages.isEmpty)
        XCTAssertEqual(model.messages.count, 0)
    }

    func testDeltaWithoutStartUsesLastKnownSeqAsBaseline() {
        let model = makeModel()
        model.applyHistoryPage(page([message(3, role: "user", text: "问题")]), replacing: true)
        model.applyFollowFrame(MCLSessionFollowFrame(type: "delta", kind: "text", text: "答复"))
        model.applyFollowFrame(MCLSessionFollowFrame(type: "stream_end", committed: true))
        XCTAssertEqual(model.chatSession.messages.count, 2)
        XCTAssertTrue(model.chatSession.messages.last?.isStreaming == true)

        // A refresh with no new assistant message must keep the live text
        // visible instead of flashing it away.
        model.clearLiveIfFinalized()
        XCTAssertEqual(model.chatSession.messages.count, 2)
        XCTAssertEqual(model.chatSession.messages.last?.content, "答复")

        model.applyHistoryPage(page([
            message(3, role: "user", text: "问题"),
            message(4, text: "答复"),
        ]))
        model.clearLiveIfFinalized()
        XCTAssertEqual(model.chatSession.messages.count, 2)
        XCTAssertFalse(model.chatSession.messages.contains { $0.isStreaming })
        XCTAssertEqual(model.chatSession.messages.last?.content, "答复")
    }

    func testPendingQuestionAlsoCountsAsWaitingForComputer() {
        let model = makeModel()
        model.applyHistoryPage(page([], running: true, pendingInput: ["question"]), replacing: true)
        XCTAssertTrue(model.pendingApproval)
        XCTAssertTrue(model.isRunning)
        model.applyHistoryPage(page([], running: true, pendingInput: ["other"]), replacing: true)
        XCTAssertFalse(model.pendingApproval)
    }
}
