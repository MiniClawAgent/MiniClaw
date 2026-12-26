import Foundation

/// 指示器点击后要展示的内容（与外观无关的值）。
enum IndicatorContent: Equatable {
    case thinking(id: UUID, text: String)
    case tools([ToolDetail])
    /// [S203] 点击消息状态指示器（完成/暂停/失败/停止/中断/回复中）打开的回复快照。
    case replyStatus(messageID: UUID, status: RowStatus)
}

/// **所有指示器共用的唯一外观描述**：思考、工具、+N 都是同一个 badge。
/// 内容差异由 `layout` 表达，格式差异只有一份 `drawBadge` 实现。
struct IndicatorBadge: Equatable {
    enum Tone: Equatable {
        case success
        case running
        case interrupted
        case neutral
        /// [S203] 回复失败（红色；工具失败仍用 interrupted 橙色）。
        case failure
    }

    /// 显示形态：思考是带文案/耗时的胶囊，工具与 +N 是纯图标圆球。
    enum Layout: Equatable {
        case capsule(durationText: String?)
        case circle
        case overflow(count: Int)
    }

    let symbol: String
    let label: String
    let tone: Tone
    let layout: Layout
    let content: IndicatorContent
    /// [S86] 这个 badge 本身代表的工具 id（overflow/思考为 nil）。content 里可以放整组工具，
    /// 但打开卡片时要先定位到用户点的这一张。
    let anchorToolID: UUID?

    /// [S220] 溢出徽标只显示 `+N`，不再同时画“三个点”的 ellipsis 符号。
    var showsSymbol: Bool {
        if case .overflow = layout { return false }
        return true
    }
}

/// `Indicator` → `IndicatorBadge` 的**唯一转换点**。
/// 新增一种指示器只改这里；绘制层只认 IndicatorBadge。
enum IndicatorPresentation {
    static func badge(for indicator: Indicator, groupTools: [ToolDetail] = []) -> IndicatorBadge {
        switch indicator {
        case .thinking(_, let id, let text, let startedAt, let endedAt, let isRunning):
            return IndicatorBadge(symbol: "wand.and.stars",
                                  label: String(localized: "deep_thinking"),
                                  // [S219] 正在思考 → 与工具 running 同款蓝色外框；思考完成才绿色。
                                  tone: isRunning ? .running : .success,
                                  layout: .capsule(durationText: ThinkingDurationFormatter.text(
                                      startedAt: startedAt, endedAt: endedAt)),
                                  content: .thinking(id: id, text: text),
                                  anchorToolID: nil)
        case .tool(let detail):
            return IndicatorBadge(symbol: symbol(for: detail.name),
                                  label: "",
                                  tone: tone(of: detail),
                                  layout: .circle,
                                  content: .tools(groupTools.isEmpty ? [detail] : groupTools),
                                  anchorToolID: detail.id)
        }
    }

    /// 超出平铺上限时，把被折叠的工具收进一个同格式的 +N 圆球。
    static func overflow(_ details: [ToolDetail]) -> IndicatorBadge {
        IndicatorBadge(symbol: "ellipsis", label: "+\(details.count)",
                       tone: .neutral, layout: .overflow(count: details.count),
                       content: .tools(details), anchorToolID: nil)
    }

    static func tone(of detail: ToolDetail) -> IndicatorBadge.Tone {
        if detail.wasInterrupted { return .interrupted }
        if detail.success { return .success }
        // [S83] success=false 不再一律当 running：历史里的失败工具（isRunning=false）不能永远转圈。
        return detail.isRunning ? .running : .interrupted
    }

    static func symbol(for toolName: String) -> String {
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


/// [S188] 思考指示器的耗时文案：不到 1 分钟只显示秒（1s），否则 m分+s秒（1m30s）。
enum ThinkingDurationFormatter {
    static func text(startedAt: Date?, endedAt: Date?) -> String? {
        guard let startedAt, let endedAt else { return nil }
        return string(endedAt.timeIntervalSince(startedAt))
    }

    static func string(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "" }
        // [S192] <10s 精确到 0.1s（0.6s 不能显示成 0s）；>=10s 不显示小数。
        let tenths = max(0, Int((seconds * 10).rounded()))
        if tenths < 100 {
            return "\(tenths / 10).\(tenths % 10)s"
        }
        let total = tenths / 10
        if total < 60 { return "\(total)s" }
        return "\(total / 60)m\(total % 60)s"
    }
}
