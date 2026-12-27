import Foundation

enum RowRole: String, Equatable {
    case user
    case assistant
    case other
}

/// 工具详情所需的最小数据（值类型，随行投影一起走，不回读 UI）。
struct ToolDetail: Equatable {
    let id: UUID
    /// [S145] 模型工具调用 id（tool_call.id）：把 browser 完成时提前抓的截图精确关联回这张卡。
    let callID: String?
    let name: String
    let success: Bool
    let arguments: String
    let resultText: String
    let duration: TimeInterval?
    let wasInterrupted: Bool
    let startedAt: Date
    /// [S83] 该工具此刻是否仍在执行（只对「消息还在流式」且尚未 success/中断的工具为 true）。
    /// success=false 既可能是「运行中」也可能是「已失败」——没有这个字段时，完成的失败工具
    /// 会被永久显示成「回复中」。
    let isRunning: Bool
}

extension ToolDetail {
    /// 人话摘要：参数里的 activity（旧 UI 的工具指示器文案来源）。
    var activity: String? {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["activity"] as? String, !text.isEmpty else { return nil }
        return text
    }

    /// 参数 JSON 的缩进格式（详情页用，纯变换）。
    var formattedArguments: String {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object,
                                                       options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else { return arguments }
        return text
    }
}

/// 一轮里的一个指示器。思考指示器开启新一轮，工具指示器跟在本轮思考指示器之后。
enum Indicator: Equatable {
    /// [S188] startedAt/endedAt 来自 ReasoningSegment：胶囊时间显示用。
    /// [S219] isRunning = 该思考仍在流式生成（边框用工具同款蓝色），false 才是完成绿色。
    case thinking(index: Int, id: UUID, text: String, startedAt: Date?, endedAt: Date?, isRunning: Bool = false)
    case tool(ToolDetail)

    var id: UUID {
        switch self {
        case .thinking(_, let id, _, _, _, _): return id
        case .tool(let detail): return detail.id
        }
    }
}

/// 消息终态/运行态（状态行的唯一输入）。
struct RowStatus: Equatable {
    enum State: Equatable {
        case responding
        case paused
        case completed
        case stopped
        case interrupted
        case error(message: String, kind: String?)
    }

    let state: State
    let elapsed: Double?
    let speed: Double?
    /// [S203] 回复快照：本条回复实际使用的模型名。
    let modelName: String?
    /// [S203] 本条回复终态时间（完成/暂停/失败/停止/中断）；旧消息可能为 nil。
    let finishedAt: Date?
    /// [S203] 本条回复本轮累计 token 用量；旧消息可能为 nil。
    let tokenUsage: ReplyTokenUsage?

    init(state: State, elapsed: Double?, speed: Double?,
         modelName: String? = nil, finishedAt: Date? = nil,
         tokenUsage: ReplyTokenUsage? = nil) {
        self.state = state
        self.elapsed = elapsed
        self.speed = speed
        self.modelName = modelName
        self.finishedAt = finishedAt
        self.tokenUsage = tokenUsage
    }
}

/// 行的种类。携带绘图所需的最小信息，不含任何布局/高度状态。
enum RowKind: Equatable {
    case userText
    /// 用户消息随带的附件（会话相对路径），同一行平铺 chip。
    case attachments([String])
    /// [S180] 无文字、纯音频的用户消息：内嵌语音消息卡片（点击播放）。
    case audioMessage([String])
    /// 每条助手消息一行的身份头（✨ + 名字）。
    case header(name: String)
    /// [MCL] 远程会话身份头：使用连接电脑的 agent 头像与名字。
    case remoteHeader(name: String, avatar: String)
    case assistantText
    /// 同一轮的思考 + 工具指示器，合并成一行。
    case indicators([Indicator])
    case status(RowStatus)
    /// [S160] 折叠上方（上下文压缩）的锚点标记：显示在锚点消息全部行之后。
    case compactedContext
    /// [S232] 用户刚点了「压缩上下文」、摘要还在生成：在锚点消息下方先显示
    /// 「预压缩上下文」虚线提示，完成后由 .compactedContext 接手。
    case preCompactingContext
}

/// 一行 = 一个稳定身份 + 一段内容。id 与内容无关的状态（展开、选中）一律不进这里。
struct Row: Equatable, Identifiable {
    let id: String
    let messageID: UUID
    let role: RowRole
    let kind: RowKind
    let markdown: String
}

/// 投影输入的值类型快照：让 `RowProjection` 不依赖 UI 对象，可离线复算。
struct RowSource: Equatable {
    struct Reasoning: Equatable {
        let id: UUID
        let text: String
        let position: Int
        let order: Int
        /// 迭代轮次（1-based）。
        let index: Int
        /// [S188] 思考起止时间：列表思考胶囊显示耗时。
        let startedAt: Date?
        let endedAt: Date?

        init(id: UUID, text: String, position: Int, order: Int, index: Int,
             startedAt: Date? = nil, endedAt: Date? = nil) {
            self.id = id
            self.text = text
            self.position = position
            self.order = order
            self.index = index
            self.startedAt = startedAt
            self.endedAt = endedAt
        }
    }

    struct Tool: Equatable {
        let id: UUID
        let name: String
        let success: Bool
        let position: Int
        let order: Int
        let detail: ToolDetail
    }

    let id: UUID
    let role: RowRole
    let content: String
    let reasoning: [Reasoning]
    let tools: [Tool]
    /// 仅助手消息有状态行。
    let status: RowStatus?
    /// 头部名字（助手身份的唯一来源）。
    let headerName: String
    /// 用户消息的附件相对路径（"attachments/<name>"）。
    let attachments: [String]
    /// [MCL] 远程会话的 agent 头像；nil 时用本机 ✨。
    var headerAvatar: String? = nil
    /// [MCL] 纯过程组（只含思考/工具）不显示状态行，避免回复未完成时出现「已完成」。
    var suppressesStatus: Bool = false

    /// `ChatMessage` → 值类型快照的**唯一转换点**。
    static func make(from message: ChatMessage) -> RowSource {
        RowSource(
            id: message.id,
            role: RowRole(message.role),
            content: message.content,
            reasoning: message.reasoningSegments.map {
                Reasoning(id: $0.id, text: $0.text, position: $0.position,
                          order: $0.timelineOrder, index: $0.index,
                          startedAt: $0.startedAt, endedAt: $0.endedAt)
            },
            tools: message.toolCalls.map {
                Tool(id: $0.id, name: $0.name, success: $0.success,
                     position: $0.position, order: $0.timelineOrder,
                     detail: ToolDetail(id: $0.id, callID: $0.callID, name: $0.name, success: $0.success,
                                        arguments: $0.arguments, resultText: $0.resultText,
                                        duration: $0.duration,
                                        wasInterrupted: $0.wasInterrupted,
                                        startedAt: $0.timestamp,
                                        isRunning: message.isStreaming && $0.isRunning))
            },
            status: message.role == .assistant ? status(of: message) : nil,
            headerName: message.headerNameOverride ?? SoulStore.cachedMetadata.name,
            attachments: message.attachments,
            headerAvatar: message.headerAvatarOverride,
            suppressesStatus: message.suppressesStatusIndicator
        )
    }

    /// 状态判定的唯一规则（不把文案拼进正文）。
    private static func status(of message: ChatMessage) -> RowStatus {
        let state: RowStatus.State
        if let error = message.errorText {
            state = .error(message: error, kind: message.errorKind)
        } else if message.isPaused {
            state = .paused
        } else if message.isStreaming {
            state = .responding
        } else if message.wasStopped == true {
            state = .stopped
        } else if message.wasInterrupted {
            state = .interrupted
        } else {
            state = .completed
        }
        return RowStatus(state: state, elapsed: message.taskElapsedSeconds,
                         speed: message.outputSpeedTPS,
                         modelName: message.replyModelName,
                         finishedAt: message.replyFinishedAt,
                         tokenUsage: message.replyUsage)
    }
}

extension RowRole {
    init(_ role: MessageRole) {
        switch role {
        case .user: self = .user
        case .assistant: self = .assistant
        case .tool, .system: self = .other
        }
    }
}

/// 消息 → 行的**唯一投影**。数组顺序即消息顺序（Domain 只追加、不重排），不再排序。
enum RowProjection {
    /// - Parameter showThinking: 设置→通用→「显示思考过程」。false 时只从指示器行里
    ///   去掉 `.thinking` 指示器（工具指示器、它们的分组/轮次、正文切片位置都不变），
    ///   某轮只有思考没有工具时整行省略。分组仍按思考标记划界，因此工具不会被揉成一行。
    static func rows(from sources: [RowSource], showThinking: Bool = true,
                     compactAnchorID: UUID? = nil,
                     preCompactingAnchorID: UUID? = nil) -> [Row] {
        var rows: [Row] = []
        for source in sources {
            switch source.role {
            case .user:
                if !source.content.isEmpty {
                    rows.append(textRow(source: source, start: 0, text: source.content, kind: .userText))
                }
                if !source.attachments.isEmpty {
                    // [S180] 无文字、全部是音频的用户消息 → 独立 audioMessage 行（可点击播放）；
                    // 带文字或混有其他附件仍走旧的 attachments chip 行。
                    let isAudioOnly = source.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && source.attachments.allSatisfy {
                            AttachmentKind.from(ext: ($0 as NSString).pathExtension) == .audio
                        }
                    rows.append(Row(id: "\(source.id.uuidString):attachments",
                                    messageID: source.id, role: .user,
                                    kind: isAudioOnly ? .audioMessage(source.attachments)
                                                      : .attachments(source.attachments),
                                    markdown: ""))
                }
            case .assistant:
                let headerKind: RowKind
                if let avatar = source.headerAvatar, !avatar.isEmpty {
                    headerKind = .remoteHeader(name: source.headerName, avatar: avatar)
                } else {
                    headerKind = .header(name: source.headerName)
                }
                rows.append(Row(id: "\(source.id.uuidString):header", messageID: source.id,
                                role: .assistant, kind: headerKind,
                                markdown: ""))
                rows.append(contentsOf: assistantRows(source, showThinking: showThinking))
            case .other:
                break
            }
            // [S160] 锚点之上的历史已压缩成摘要，锚点本身仍是保留的历史起点；
            // 在锚点整条消息（含 status）下方放一条可见标记，给用户压缩已发生的反馈。
            // [S232] 手动点击压缩后摘要生成期间先显示「预压缩上下文」；
            // 已在压缩中的同一位置优先显示预压缩，完成后自动换回已压缩。
            if preCompactingAnchorID == source.id, source.role != .other {
                rows.append(Row(id: "\(source.id.uuidString):preCompactingContext",
                                messageID: source.id, role: source.role,
                                kind: .preCompactingContext, markdown: ""))
            } else if compactAnchorID == source.id, source.role != .other {
                rows.append(Row(id: "\(source.id.uuidString):compactedContext",
                                messageID: source.id, role: source.role,
                                kind: .compactedContext, markdown: ""))
            }
        }
        return rows
    }

    /// 指示器按**全局时间线 `timelineOrder`** 交错排列，遇到思考指示器就开新一轮。
    ///
    /// 为什么不用 `position`：它是正文字符插入位置，真机数据里几乎所有工具事件都是 0，
    /// 不是轮号。轮次由思考段（index=迭代轮次）在 timelineOrder 上划界。
    private static func assistantRows(_ source: RowSource, showThinking: Bool) -> [Row] {
        struct Marker {
            let order: Int
            let position: Int
            let startsRound: Bool
            let roundKey: String
            let indicator: Indicator
        }

        let count = source.content.count
        // [S219] “正在思考”= 消息仍在 responding + 最新思考之后还没有工具/正文开始。
        // ReasoningSegment.endedAt 每个词元都刷新（不是完成时间），不能拿它判状态。
        let activeThinkingID: UUID? = {
            guard source.status?.state == .responding,
                  let latest = source.reasoning.max(by: { $0.order < $1.order }) else { return nil }
            if source.tools.contains(where: { $0.order > latest.order }) { return nil }
            if source.content.count > latest.position { return nil }
            return latest.id
        }()
        var markers: [Marker] = []
        for r in source.reasoning {
            markers.append(Marker(order: r.order,
                                  position: min(max(0, r.position), count),
                                  startsRound: true, roundKey: r.id.uuidString,
                                  indicator: .thinking(index: r.index, id: r.id, text: r.text,
                                                       startedAt: r.startedAt, endedAt: r.endedAt,
                                                       isRunning: r.id == activeThinkingID)))
        }
        for t in source.tools {
            markers.append(Marker(order: t.order,
                                  position: min(max(0, t.position), count),
                                  startsRound: false, roundKey: "",
                                  indicator: .tool(t.detail)))
        }
        markers.sort { ($0.order, $0.startsRound ? 0 : 1) < ($1.order, $1.startsRound ? 0 : 1) }

        struct Group {
            var key: String
            var position: Int
            var indicators: [Indicator]
        }
        var groups: [Group] = []
        var currentKey = "leading"
        for marker in markers {
            if marker.startsRound { currentKey = marker.roundKey }
            if let last = groups.last, last.key == currentKey {
                groups[groups.count - 1].indicators.append(marker.indicator)
                groups[groups.count - 1].position = min(last.position, marker.position)
            } else {
                groups.append(Group(key: currentKey, position: marker.position,
                                    indicators: [marker.indicator]))
            }
        }

        var rows: [Row] = []
        var cursor = 0
        for group in groups {
            if group.position > cursor {
                let piece = slice(source.content, from: cursor, to: group.position)
                // 只含换行/空白的切片不可显示，但它仍会排出一整行高度 → 思考指示器之间
                // 出现莫名大空白（多轮工具调用时模型常吐 '\n\n\n\n'）。
                if !isBlank(piece) {
                    rows.append(textRow(source: source, start: cursor, text: piece,
                                        kind: .assistantText))
                }
                cursor = group.position
            }
            let visibleIndicators = showThinking ? group.indicators : group.indicators.filter {
                if case .thinking = $0 { return false }
                return true
            }
            if visibleIndicators.isEmpty { continue }
            let thinkingText = showThinking ? group.indicators.compactMap {
                if case .thinking(_, _, let text, _, _, _) = $0 { return text }
                return nil
            }.joined(separator: "\n") : ""
            rows.append(Row(id: "\(source.id.uuidString):\(group.key):indicators",
                            messageID: source.id, role: .assistant,
                            kind: .indicators(visibleIndicators), markdown: thinkingText))
        }
        if cursor < count {
            let piece = slice(source.content, from: cursor, to: count)
            if !isBlank(piece) {
                rows.append(textRow(source: source, start: cursor, text: piece,
                                    kind: .assistantText))
            }
        }
        if let status = source.status, !source.suppressesStatus {
            rows.append(Row(id: "\(source.id.uuidString):status", messageID: source.id,
                            role: .assistant, kind: .status(status), markdown: ""))
        }
        return rows
    }

    private static func textRow(source: RowSource, start: Int, text: String, kind: RowKind) -> Row {
        Row(id: "\(source.id.uuidString):\(start)", messageID: source.id,
            role: source.role, kind: kind, markdown: text)
    }

    private static func slice(_ text: String, from: Int, to: Int) -> String {
        let start = text.index(text.startIndex, offsetBy: from)
        let end = text.index(text.startIndex, offsetBy: to)
        return String(text[start..<end])
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
