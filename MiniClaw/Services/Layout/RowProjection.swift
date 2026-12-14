import Foundation

enum RowRole: String, Equatable {
    case user
    case assistant
    case other
}

/// 行的种类。携带绘图所需的最小信息，不含任何布局/高度状态。
enum RowKind: Equatable {
    case userText
    case assistantText
    case thinking(index: Int)
    case tool(name: String, success: Bool)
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
            }
        )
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

    /// 正文按事件 `position` 切段，事件按 `timelineOrder` 交错插入；
    /// 文本行 id = 消息 id + 起始字符偏移，事件行 id = 事件自身 id（两者都稳定）。
    private static func assistantRows(_ source: RowSource) -> [Row] {
        struct Marker {
            let position: Int
            let order: Int
            let row: Row
        }

        let count = source.content.count
        var markers: [Marker] = []
        for r in source.reasoning {
            markers.append(Marker(
                position: min(max(0, r.position), count), order: r.order,
                row: Row(id: "thinking:\(r.id.uuidString)", messageID: source.id,
                         role: .assistant, kind: .thinking(index: r.order), markdown: r.text)))
        }
        for t in source.tools {
            markers.append(Marker(
                position: min(max(0, t.position), count), order: t.order,
                row: Row(id: "tool:\(t.id.uuidString)", messageID: source.id,
                         role: .assistant, kind: .tool(name: t.name, success: t.success),
                         markdown: "")))
        }
        markers.sort { ($0.order, $0.position) < ($1.order, $1.position) }

        var rows: [Row] = []
        var cursor = 0
        for marker in markers {
            if marker.position > cursor {
                rows.append(textRow(source: source, start: cursor,
                                    text: slice(source.content, from: cursor, to: marker.position),
                                    kind: .assistantText))
                cursor = marker.position
            }
            rows.append(marker.row)
        }
        if cursor < count {
            rows.append(textRow(source: source, start: cursor,
                                text: slice(source.content, from: cursor, to: count),
                                kind: .assistantText))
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
