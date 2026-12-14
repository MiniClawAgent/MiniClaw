import Foundation

enum RowRole: String, Equatable {
    case user
    case assistant
    case other
}

/// 一轮里的一个指示器：思考或工具。同一轮的多个指示器画在同一行。
enum Indicator: Equatable {
    case thinking(index: Int)
    case tool(name: String, success: Bool)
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
}

/// 行的种类。携带绘图所需的最小信息，不含任何布局/高度状态。
enum RowKind: Equatable {
    case userText
    case assistantText
    /// 同一轮的思考 + 工具指示器，合并成一行。
    case indicators([Indicator])
    case status(RowStatus)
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
    }

    struct Tool: Equatable {
        let id: UUID
        let name: String
        let success: Bool
        let position: Int
        let order: Int
    }

    let id: UUID
    let role: RowRole
    let content: String
    let reasoning: [Reasoning]
    let tools: [Tool]
    /// 仅助手消息有状态行。
    let status: RowStatus?

    /// `ChatMessage` → 值类型快照的**唯一转换点**。
    static func make(from message: ChatMessage) -> RowSource {
        RowSource(
            id: message.id,
            role: RowRole(message.role),
            content: message.content,
            reasoning: message.reasoningSegments.map {
                Reasoning(id: $0.id, text: $0.text, position: $0.position, order: $0.timelineOrder)
            },
            tools: message.toolCalls.map {
                Tool(id: $0.id, name: $0.name, success: $0.success,
                     position: $0.position, order: $0.timelineOrder)
            },
            status: message.role == .assistant ? status(of: message) : nil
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
                         speed: message.outputSpeedTPS)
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
    static func rows(from sources: [RowSource]) -> [Row] {
        var rows: [Row] = []
        for source in sources {
            switch source.role {
            case .user:
                guard !source.content.isEmpty else { continue }
                rows.append(textRow(source: source, start: 0, text: source.content, kind: .userText))
            case .assistant:
                rows.append(contentsOf: assistantRows(source))
            case .other:
                continue
            }
        }
        return rows
    }

    /// 正文按 `position` 切段；**同一 position（轮边界）的指示器合并成一行**，
    /// 下一轮自然成为新的一行。指示器顺序取 `timelineOrder`。
    private static func assistantRows(_ source: RowSource) -> [Row] {
        struct Marker {
            let position: Int
            let order: Int
            let indicator: Indicator
        }

        let count = source.content.count
        var markers: [Marker] = []
        for r in source.reasoning {
            markers.append(Marker(position: min(max(0, r.position), count), order: r.order,
                                 indicator: .thinking(index: r.order)))
        }
        for t in source.tools {
            markers.append(Marker(position: min(max(0, t.position), count), order: t.order,
                                 indicator: .tool(name: t.name, success: t.success)))
        }
        markers.sort { ($0.position, $0.order) < ($1.position, $1.order) }

        // 轮边界 = position；同一轮的全部指示器进同一行（唯一分组口径）。
        var groups: [(position: Int, indicators: [Indicator])] = []
        for marker in markers {
            if groups.last?.position == marker.position {
                groups[groups.count - 1].indicators.append(marker.indicator)
            } else {
                groups.append((marker.position, [marker.indicator]))
            }
        }

        var rows: [Row] = []
        var cursor = 0
        for group in groups {
            if group.position > cursor {
                rows.append(textRow(source: source, start: cursor,
                                    text: slice(source.content, from: cursor, to: group.position),
                                    kind: .assistantText))
                cursor = group.position
            }
            rows.append(Row(id: "\(source.id.uuidString):\(group.position):indicators",
                            messageID: source.id, role: .assistant,
                            kind: .indicators(group.indicators), markdown: ""))
        }
        if cursor < count {
            rows.append(textRow(source: source, start: cursor,
                                text: slice(source.content, from: cursor, to: count),
                                kind: .assistantText))
        }
        if let status = source.status {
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
}
