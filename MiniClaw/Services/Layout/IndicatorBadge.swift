import Foundation

/// 指示器点击后要展示的内容（与外观无关的值）。
enum IndicatorContent: Equatable {
    case thinking(String)
    case tools([ToolDetail])
}

/// **所有指示器共用的唯一外观描述**：思考、工具、+N 都是同一个 badge。
/// 改这里的字段或 `IndicatorPresentation`，所有指示器的显示格式一起改。
struct IndicatorBadge: Equatable {
    enum Tone: Equatable {
        case success
        case running
        case interrupted
        case neutral
    }

    let symbol: String
    let label: String
    let tone: Tone
    let content: IndicatorContent
}

/// `Indicator` → `IndicatorBadge` 的**唯一转换点**。
/// 新增一种指示器只改这里；绘制层只认 IndicatorBadge，不区分思考/工具。
enum IndicatorPresentation {
    static func badge(for indicator: Indicator) -> IndicatorBadge {
        switch indicator {
        case .thinking(_, let text):
            return IndicatorBadge(symbol: "wand.and.stars",
                                  label: String(localized: "deep_thinking"),
                                  tone: .success, content: .thinking(text))
        case .tool(let detail):
            return IndicatorBadge(symbol: symbol(for: detail.name),
                                  label: detail.name,
                                  tone: tone(of: detail), content: .tools([detail]))
        }
    }

    /// 超出平铺上限时，把被折叠的工具收进一个同格式的 +N badge。
    static func overflow(_ details: [ToolDetail]) -> IndicatorBadge {
        IndicatorBadge(symbol: "ellipsis", label: "+\(details.count)",
                       tone: .neutral, content: .tools(details))
    }

    private static func tone(of detail: ToolDetail) -> IndicatorBadge.Tone {
        if detail.wasInterrupted { return .interrupted }
        return detail.success ? .success : .running
    }

    private static func symbol(for toolName: String) -> String {
        let name = toolName.lowercased()
        if name.contains("shell") || name.contains("terminal") { return "terminal" }
        if name.contains("browser") { return "globe" }
        if name.contains("image") || name.contains("vision") { return "photo" }
        if name.contains("memory") { return "brain.head.profile" }
        if name.contains("subagent") { return "person.2.fill" }
        if name.contains("write") || name.contains("edit") { return "square.and.pencil" }
        if name.contains("read") || name.contains("document") { return "doc.text" }
        return "wrench.and.screwdriver"
    }
}
