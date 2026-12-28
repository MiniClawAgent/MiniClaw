import Foundation
import Combine
import CryptoKit

/// [MCL] One display-safe history message returned by the Host (M4).
/// Mirrors only user-visible content; system prompts/developer messages and
/// provider metadata are filtered out on the Host before they reach this DTO.
struct MCLHistoryMessage: Codable, Equatable, Sendable {
    let id: String
    let seq: Int?
    let role: String
    let text: String
    let reasoning: [String]
    let tools: [MCLHistoryTool]
    let createdAt: Double?
    /// [MCL] Completed-turn usage/model/finish snapshot attached to the closing reply.
    let usage: MCLTurnUsage?
    let modelName: String?
    let finishedAt: Double?
    /// True only for the closing visible reply of a completed turn.
    let finalReply: Bool?

    init(id: String, seq: Int?, role: String, text: String,
         reasoning: [String], tools: [MCLHistoryTool], createdAt: Double?,
         usage: MCLTurnUsage? = nil, modelName: String? = nil, finishedAt: Double? = nil,
         finalReply: Bool? = nil) {
        self.id = id
        self.seq = seq
        self.role = role
        self.text = text
        self.reasoning = reasoning
        self.tools = tools
        self.createdAt = createdAt
        self.usage = usage
        self.modelName = modelName
        self.finishedAt = finishedAt
        self.finalReply = finalReply
    }
}

struct MCLTurnUsageRoute: Codable, Equatable, Sendable {
    let provider: String
    let model: String
}

struct MCLTurnUsage: Codable, Equatable, Sendable {
    let uncachedInputTokens: Int
    let outputTokens: Int
    let totalTokens: Int
    let cacheReadTokens: Int?
    let cacheWriteTokens: Int?
    let reasoningTokens: Int?
    let routes: [MCLTurnUsageRoute]?
}

struct MCLHistoryTool: Codable, Equatable, Sendable {
    let id: String
    let callID: String
    let name: String
    let arguments: String
    let resultText: String
    let success: Bool
    /// Host reports a tool-call whose `tool/result` has not arrived yet.
    let pending: Bool?
}

struct MCLSessionRunState: Codable, Equatable, Sendable {
    let active: Bool
    let running: Bool
    let pendingInput: [String]
}

struct MCLHistoryPage: Codable, Equatable, Sendable {
    let sessionId: String
    let messages: [MCLHistoryMessage]
    let cursor: Int?
    let hasMore: Bool
    let state: MCLSessionRunState?
}

/// [MCL] Normalized session.follow frame. The App only reacts to display-safe
/// fields and never touches raw DSH wire events.
struct MCLSessionFollowFrame: Codable, Equatable, Sendable {
    let type: String
    let cursor: Int?
    let hasMore: Bool?
    let messages: [MCLHistoryMessage]?
    let eventType: String?
    let kind: String?
    let text: String?
    let committed: Bool?
    let startedAfterSeq: Int?
    let message: String?

    init(type: String, cursor: Int? = nil, hasMore: Bool? = nil,
         messages: [MCLHistoryMessage]? = nil, eventType: String? = nil,
         kind: String? = nil, text: String? = nil, committed: Bool? = nil,
         startedAfterSeq: Int? = nil, message: String? = nil) {
        self.type = type
        self.cursor = cursor
        self.hasMore = hasMore
        self.messages = messages
        self.eventType = eventType
        self.kind = kind
        self.text = text
        self.committed = committed
        self.startedAfterSeq = startedAfterSeq
        self.message = message
    }
}

enum MCLRemoteSessionSupport {
    /// Deterministic UUID derived from a remote message key so re-rendering the
    /// same DSH message keeps the same row identity (and height cache entry).
    static func stableUUID(_ value: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func chatMessage(from message: MCLHistoryMessage, hostID: String, sessionID: String,
                            agentName: String = "Agent") -> ChatMessage {
        let key = "\(hostID)|\(sessionID)|\(message.seq.map(String.init) ?? message.id)|\(message.role)"
        let role: MessageRole = message.role == "user" ? .user : .assistant
        let chatMessage = ChatMessage(
            id: stableUUID(key), role: role, content: message.text
        )
        if let createdAt = message.createdAt {
            chatMessage.createdAt = Date(timeIntervalSince1970: createdAt / 1000)
        }
        if !message.reasoning.isEmpty {
            chatMessage.reasoningSegments = message.reasoning.enumerated().map { index, text in
                ReasoningSegment(index: index + 1, text: text, position: 0, timelineOrder: index)
            }
        }
        if !message.tools.isEmpty {
            chatMessage.toolCalls = message.tools.enumerated().map { index, tool in
                ToolCallEvent(
                    id: stableUUID("\(key)|tool|\(tool.callID)|\(index)"),
                    name: tool.name,
                    callID: tool.callID,
                    arguments: tool.arguments,
                    resultText: tool.resultText,
                    success: tool.success,
                    isRunning: tool.pending == true,
                    timestamp: Date(timeIntervalSince1970: (message.createdAt ?? 0) / 1000),
                    timelineOrder: message.reasoning.count + index
                )
            }
        }
        let normalizedAgentName = agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayAgent = normalizedAgentName.isEmpty ? "Agent" : normalizedAgentName
        chatMessage.headerNameOverride = displayAgent
        chatMessage.headerAvatarOverride = MCLRuntimeState.agentAvatar(forName: displayAgent)
        let isProcessGroup =
            message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!message.reasoning.isEmpty || !message.tools.isEmpty)
        // Only the closing reply of a completed turn may show "completed".
        // Process groups and intermediate replies stay status-less; the live
        // streaming bubble itself still shows "replying".
        chatMessage.suppressesStatusIndicator = isProcessGroup || message.finalReply != true
        chatMessage.replyFinishedAt = message.finishedAt.map {
            Date(timeIntervalSince1970: $0 / 1000)
        }
        if let modelName = message.modelName, !modelName.isEmpty {
            chatMessage.replyModelName = modelName
        }
        if let usage = message.usage {
            let cachedRead = max(0, usage.cacheReadTokens ?? 0)
            let cachedWrite = max(0, usage.cacheWriteTokens ?? 0)
            let uncached = max(0, usage.uncachedInputTokens)
            let output = max(0, usage.outputTokens)
            let knownPrompt = uncached + cachedRead + cachedWrite
            let exactPrompt = max(0, usage.totalTokens - output)
            chatMessage.replyUsage = ReplyTokenUsage(
                input: max(knownPrompt, exactPrompt),
                output: output,
                cachedRead: cachedRead,
                cachedWrite: cachedWrite
            )
            let routes = usage.routes?.map { "\($0.provider)/\($0.model)" }.joined(separator: ", ")
            chatMessage.replyModelName = message.modelName
                ?? (routes?.isEmpty == false ? routes : nil)
        }
        chatMessage.setPhase(.finished)
        return chatMessage
    }

    static func localizedMessage(for error: Error) -> String {
        if let transportError = error as? MCLClientTransportError {
            switch transportError {
            case .notConnected:
                return String(localized: "mcl_pairing_error_not_paired")
            case .serverError(let payload):
                switch payload.code {
                case "MCL_NO_ACTIVE_TURN":
                    return String(localized: "mcl_remote_no_active_turn")
                case "MCL_SESSION_FORBIDDEN":
                    return String(localized: "mcl_pairing_error_generic")
                case "MCL_INTERACTION_EXPIRED":
                    return String(localized: "mcl_remote_interaction_expired")
                default:
                    return payload.message.isEmpty ? String(localized: "mcl_pairing_error_generic") : payload.message
                }
            case .timedOut:
                return String(localized: "mcl_pairing_error_network")
            default:
                return String(localized: "mcl_pairing_error_generic")
            }
        }
        return error.localizedDescription.isEmpty ? String(localized: "mcl_pairing_error_generic") : error.localizedDescription
    }

    static func localizedDisplayReason(_ reasons: [String: String]?) -> String? {
        guard let reasons, !reasons.isEmpty else { return nil }
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        let key = code == "zh" ? "zh-Hans" : code
        return reasons[key] ?? reasons["en"] ?? reasons.values.first
    }
}

extension MCLSessionFollowFrame {
    static func decode(from value: MCLJSONValue) throws -> MCLSessionFollowFrame {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(MCLSessionFollowFrame.self, from: data)
    }
}

/// [MCL] M4 remote conversation state. Owns an in-memory synthetic ChatSession
/// for reusing the existing RowProjection/ChatListController renderer; it never
/// writes into the local SessionManager database.
@MainActor
final class MCLRemoteConversationModel: ObservableObject {
    let hostID: String
    @Published private(set) var summary: MCLSessionSummary
    let chatSession: ChatSession
    private let connection: MCLConnectionController

    @Published private(set) var revision = 0
    @Published private(set) var agentName: String
    @Published private(set) var messages: [MCLHistoryMessage] = []
    @Published private(set) var hasMore = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var isSending = false
    @Published private(set) var isStopping = false
    @Published private(set) var isRunning = false
    @Published private(set) var pendingInput: [String] = []
    @Published private(set) var isFollowing = false
    @Published var errorText: String?

    private var loadedAllOlder = false
    private var liveText = ""
    private var liveReasoning: [String] = []
    private var liveUUID: UUID?
    private var liveAfterSeq: Int?
    private var liveStreamActive = false
    private var started = false
    private var refreshTask: Task<Void, Never>?
    private var refreshPending = false
    private var followAttempt = 0
    private var didLoadInitial = false

    init(hostID: String, summary: MCLSessionSummary,
         connection: MCLConnectionController = .shared) {
        self.hostID = hostID
        self.summary = summary
        self.agentName = MCLRuntimeState.shared.agentName(for: hostID) ?? "Agent"
        self.connection = connection
        self.chatSession = ChatSession(
            id: MCLRemoteSessionSupport.stableUUID("remote-session|\(hostID)|\(summary.id)"),
            title: summary.title
        )
    }

    var pendingApproval: Bool {
        pendingInput.contains("approval") || pendingInput.contains("question")
    }

    var canSend: Bool {
        connection.phase == .connected && !isSending && !isLoading
    }

    var hasLoadedInitial: Bool { didLoadInitial }

    var isBusy: Bool {
        isRunning || isSending || liveStreamActive
    }

    func updateSummary(_ newSummary: MCLSessionSummary) {
        guard newSummary.id == summary.id, newSummary != summary else { return }
        summary = newSummary
        chatSession.title = newSummary.title
    }

    func updateAgentIdentity(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = trimmed.isEmpty ? "Agent" : trimmed
        guard next != agentName else { return }
        agentName = next
        syncChatSession()
    }

    func start() async {
        guard !started else { return }
        started = true
        if !didLoadInitial {
            await loadInitial()
        } else if !isLoading {
            await reloadLatest()
        }
        await startFollowingIfPossible()
    }

    /// [MCL] M4 feedback: background preload/refresh of a prefetched model.
    /// Uses the dedicated background socket so interactive sends stay fast.
    func preload(usingBackground: Bool = true) async {
        if !didLoadInitial {
            await loadInitial(usingBackground: usingBackground)
        } else if !isLoading && !isLoadingOlder {
            await reloadLatest(usingBackground: usingBackground)
        }
    }

    func connectionBecameConnected() async {
        guard started else { return }
        if messages.isEmpty && !isLoading {
            await loadInitial()
        } else {
            scheduleRefresh()
        }
        // A reconnect closes the old follow socket in the controller, so always
        // start a fresh one here; never trust a stale local `isFollowing` flag.
        await startFollowingIfPossible()
    }

    func connectionBecameDisconnected() {
        followAttempt += 1
        isFollowing = false
    }

    func leave() {
        started = false
        followAttempt += 1
        refreshTask?.cancel()
        refreshTask = nil
        refreshPending = false
        connection.stopFollowing()
        isFollowing = false
    }

    func loadInitial(usingBackground: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        do {
            let page = try await fetchHistory(usingBackground: usingBackground)
            isLoading = false
            didLoadInitial = true
            applyHistoryPage(page, replacing: true)
            MCLRemoteLog.info("History", "initial load session=\(summary.id) messages=\(page.messages.count) hasMore=\(page.hasMore) running=\(page.state?.running ?? false) bg=\(usingBackground)")
        } catch {
            isLoading = false
            errorText = String(localized: "mcl_remote_history_error")
            MCLRemoteLog.warn("History", "initial load failed session=\(summary.id) bg=\(usingBackground) error=\(MCLRemoteSessionSupport.localizedMessage(for: error))")
        }
    }

    func loadOlder() async {
        guard hasMore, !isLoadingOlder, !isLoading else { return }
        let beforeSeq = messages.compactMap(\.seq).min()
        guard let beforeSeq else { return }
        isLoadingOlder = true
        do {
            let page = try await connection.fetchRemoteHistory(
                sessionID: summary.id, beforeSeq: beforeSeq, maxMessages: 30
            )
            isLoadingOlder = false
            errorText = nil
            applyHistoryPage(page)
            MCLRemoteLog.info("History", "older load session=\(summary.id) before=\(beforeSeq) messages=\(page.messages.count) hasMore=\(page.hasMore)")
        } catch {
            isLoadingOlder = false
            errorText = String(localized: "mcl_remote_history_error")
            MCLRemoteLog.warn("History", "older load failed session=\(summary.id) before=\(beforeSeq) error=\(MCLRemoteSessionSupport.localizedMessage(for: error))")
        }
    }

    private func fetchHistory(beforeSeq: Int? = nil, maxMessages: Int = 30,
                              usingBackground: Bool = false) async throws -> MCLHistoryPage {
        if usingBackground {
            return try await connection.fetchRemoteHistoryInBackground(
                sessionID: summary.id, beforeSeq: beforeSeq, maxMessages: maxMessages
            )
        }
        return try await connection.fetchRemoteHistory(
            sessionID: summary.id, beforeSeq: beforeSeq, maxMessages: maxMessages
        )
    }

    @discardableResult
    func send(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return false }
        guard connection.phase == .connected else {
            errorText = String(localized: "mcl_pairing_error_not_paired")
            return false
        }
        isSending = true
        errorText = nil
        do {
            _ = try await connection.sendRemotePrompt(sessionID: summary.id, text: text)
            isSending = false
            isRunning = true
            scheduleRefresh()
            MCLRemoteLog.info("Session", "prompt accepted session=\(summary.id) chars=\(text.count)")
            return true
        } catch {
            isSending = false
            errorText = String(localized: "mcl_remote_send_error")
            MCLRemoteLog.warn("Session", "prompt failed session=\(summary.id) error=\(MCLRemoteSessionSupport.localizedMessage(for: error))")
            return false
        }
    }

    func stop() async {
        guard !isStopping else { return }
        guard connection.phase == .connected else {
            errorText = String(localized: "mcl_pairing_error_not_paired")
            return
        }
        isStopping = true
        errorText = nil
        do {
            _ = try await connection.cancelRemoteTurn(sessionID: summary.id)
            isStopping = false
            scheduleRefresh()
            MCLRemoteLog.info("Session", "cancel accepted session=\(summary.id)")
        } catch {
            isStopping = false
            let message = MCLRemoteSessionSupport.localizedMessage(for: error)
            errorText = message
            MCLRemoteLog.warn("Session", "cancel failed session=\(summary.id) error=\(message)")
            if message == String(localized: "mcl_remote_no_active_turn") {
                isRunning = false
            }
        }
    }

    func retry() async {
        if messages.isEmpty {
            await loadInitial()
        } else {
            await reloadLatest()
        }
        await startFollowingIfPossible()
    }

    private func startFollowingIfPossible() async {
        guard connection.phase == .connected else { return }
        followAttempt += 1
        let attempt = followAttempt
        do {
            let active = try await connection.beginFollowing(sessionID: summary.id) { [weak self] frame in
                self?.applyFollowFrame(frame)
            }
            guard attempt == followAttempt else { return }
            isFollowing = active
            MCLRemoteLog.info("Follow", "follow started session=\(summary.id) active=\(active)")
        } catch {
            guard attempt == followAttempt else { return }
            isFollowing = false
            MCLRemoteLog.warn("Follow", "follow failed session=\(summary.id) error=\(MCLRemoteSessionSupport.localizedMessage(for: error))")
        }
    }

    /// Internal so QA can exercise Host-frame merging without a live socket.
    func applyHistoryPage(_ page: MCLHistoryPage, replacing: Bool = false) {
        mergeHistory(page.messages, replace: replacing)
        if replacing {
            loadedAllOlder = !page.hasMore
            hasMore = page.hasMore
        } else if !loadedAllOlder {
            hasMore = page.hasMore
            if !page.hasMore { loadedAllOlder = true }
        }
        apply(state: page.state)
        syncChatSession()
    }

    /// Internal so QA can exercise Host-frame merging without a live socket.
    func applyFollowFrame(_ frame: MCLSessionFollowFrame) {
        switch frame.type {
        case "snapshot":
            if let incoming = frame.messages { mergeHistory(incoming) }
            if let more = frame.hasMore, !loadedAllOlder { hasMore = more }
            errorText = nil
            syncChatSession()
        case "stream_start":
            liveUUID = MCLRemoteSessionSupport.stableUUID(
                "remote-live|\(hostID)|\(summary.id)|\(UUID().uuidString)"
            )
            liveText = ""
            liveReasoning = []
            liveAfterSeq = frame.startedAfterSeq
            liveStreamActive = true
            syncChatSession()
            MCLRemoteLog.debug("Follow", "stream_start session=\(summary.id) after=\(frame.startedAfterSeq.map(String.init) ?? "nil")")
        case "delta":
            guard let kind = frame.kind, let text = frame.text, !text.isEmpty else { return }
            if !liveStreamActive {
                liveStreamActive = true
                if liveAfterSeq == nil {
                    liveAfterSeq = messages.compactMap(\.seq).max() ?? 0
                }
                if liveUUID == nil {
                    liveUUID = MCLRemoteSessionSupport.stableUUID(
                        "remote-live|\(hostID)|\(summary.id)|\(UUID().uuidString)"
                    )
                }
            }
            switch kind {
            case "text": liveText += text
            case "reasoning":
                if liveReasoning.isEmpty { liveReasoning.append("") }
                liveReasoning[liveReasoning.count - 1] += text
            default: break
            }
            syncChatSession()
        case "stream_end":
            if frame.committed == false {
                // An abandoned attempt is not part of the durable history.
                liveStreamActive = false
                clearLive()
                syncChatSession()
            } else {
                // Keep the provisional bubble in the responding state until the
                // committed final history (with usage) replaces it. Flipping to
                // `finished` here showed a premature "已完成" before the reply
                // was actually complete.
                scheduleRefresh()
                MCLRemoteLog.debug("Follow", "stream_end committed session=\(summary.id)")
            }
        case "refresh":
            scheduleRefresh()
        case "error":
            if let message = frame.message, !message.isEmpty {
                errorText = message
                MCLRemoteLog.warn("Follow", "follow frame error session=\(summary.id) error=\(message)")
            }
        default:
            break
        }
    }

    private func mergeHistory(_ incoming: [MCLHistoryMessage], replace: Bool = false) {
        var byKey: [String: MCLHistoryMessage] = [:]
        if !replace {
            for message in messages { byKey[historyKey(message)] = message }
        }
        for message in incoming { byKey[historyKey(message)] = message }
        messages = byKey.values.sorted { lhs, rhs in
            switch (lhs.seq, rhs.seq) {
            case let (l?, r?): return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return lhs.id < rhs.id
            }
        }
    }

    private func historyKey(_ message: MCLHistoryMessage) -> String {
        if let seq = message.seq { return "seq:\(seq)" }
        return "id:\(message.id)"
    }

    private func apply(state: MCLSessionRunState?) {
        guard let state else { return }
        isRunning = state.running
        pendingInput = state.pendingInput
    }

    private func scheduleRefresh() {
        refreshPending = true
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 150_000_000) } catch { break }
                guard let self else { return }
                guard self.refreshPending else { break }
                self.refreshPending = false
                await self.reloadLatest()
            }
            self?.refreshTask = nil
        }
    }

    private func reloadLatest(usingBackground: Bool = false) async {
        do {
            let page = try await fetchHistory(usingBackground: usingBackground)
            errorText = nil
            applyHistoryPage(page)
            clearLiveIfFinalized()
        } catch {
            // Keep the already visible history; the next event/reconnect retries.
            MCLRemoteLog.warn("History", "refresh failed session=\(summary.id) bg=\(usingBackground) error=\(MCLRemoteSessionSupport.localizedMessage(for: error))")
            if messages.isEmpty { errorText = String(localized: "mcl_remote_history_error") }
        }
    }

    /// Internal for QA: once the durable assistant message arrives, remove the
    /// temporary live bubble that duplicated it.
    func clearLiveIfFinalized() {
        guard let afterSeq = liveAfterSeq else {
            return
        }
        let finalized = messages.contains { $0.role == "assistant" && ($0.seq ?? -1) > afterSeq }
        if finalized {
            clearLive()
            syncChatSession()
        }
    }

    private func clearLive() {
        liveText = ""
        liveReasoning = []
        liveUUID = nil
        liveAfterSeq = nil
        liveStreamActive = false
    }

    private func syncChatSession() {
        var built = messages.map {
            MCLRemoteSessionSupport.chatMessage(
                from: $0, hostID: hostID, sessionID: summary.id, agentName: agentName
            )
        }
        if !liveText.isEmpty || !liveReasoning.isEmpty {
            let id = liveUUID ?? MCLRemoteSessionSupport.stableUUID(
                "remote-live|\(hostID)|\(summary.id)"
            )
            let live = ChatMessage(
                id: id, role: .assistant, content: liveText, isStreaming: liveStreamActive
            )
            live.headerNameOverride = agentName
            live.headerAvatarOverride = MCLRuntimeState.agentAvatar(forName: agentName)
            if !liveReasoning.isEmpty {
                live.reasoningSegments = liveReasoning.enumerated().map { index, text in
                    ReasoningSegment(index: index + 1, text: text, position: 0, timelineOrder: index)
                }
            }
            built.append(live)
        }
        chatSession.messages = built
        revision &+= 1
    }
}
