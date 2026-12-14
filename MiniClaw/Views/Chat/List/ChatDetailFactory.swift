import UIKit

/// 指示器点击 → 结构化详情弹卡的**唯一装配点**。
/// 思考与工具共用同一张卡片版式；以后改弹卡样式只改这里的字段与 ChatDetailPage 的视图。
@MainActor
enum ChatDetailFactory {
    static func present(_ content: IndicatorContent, from host: UIViewController) {
        let navigation = UINavigationController(
            rootViewController: ChatDetailController(content: page(for: content)))
        navigation.modalPresentationStyle = .pageSheet
        host.present(navigation, animated: true)
    }

    static func page(for content: IndicatorContent) -> ChatDetailPageContent {
        switch content {
        case .thinking(let text):
            return ChatDetailPageContent(
                title: String(localized: "deep_thinking"),
                symbol: "wand.and.stars",
                subtitle: String(format: String(localized: "char_count_format"), text.count),
                tone: .success,
                sections: [ChatDetailSection(title: String(localized: "thinking_content"),
                                             body: text, monospaced: false)])
        case .tools(let details):
            return toolsPage(details)
        }
    }

    private static func toolsPage(_ details: [ToolDetail]) -> ChatDetailPageContent {
        let multiple = details.count > 1
        var sections: [ChatDetailSection] = []
        for (index, detail) in details.enumerated() {
            let prefix = multiple ? "\(index + 1)/\(details.count) \(detail.name) · " : ""
            sections.append(ChatDetailSection(title: prefix + String(localized: "status"),
                                              body: statusLine(detail), monospaced: false))
            sections.append(ChatDetailSection(title: prefix + String(localized: "tool_detail_arguments"),
                                              body: detail.formattedArguments.isEmpty
                                                  ? "—" : detail.formattedArguments,
                                              monospaced: true))
            sections.append(ChatDetailSection(title: prefix + String(localized: "tool_detail_result"),
                                              body: detail.resultText.isEmpty
                                                  ? String(localized: "no_output") : detail.resultText,
                                              monospaced: true))
        }
        let first = details.first
        return ChatDetailPageContent(
            title: first?.name ?? String(localized: "tool_calls"),
            symbol: IndicatorPresentation.symbol(for: first?.name ?? ""),
            subtitle: first?.activity ?? status(first),
            tone: first.map(IndicatorPresentation.tone(of:)) ?? .neutral,
            sections: sections)
    }

    private static func statusLine(_ detail: ToolDetail) -> String {
        var line = status(detail)
        if let duration = detail.duration {
            line += " · " + String(localized: "tool_detail_duration")
                + ": \(String(format: "%.2f", duration))s"
        }
        return line
    }

    private static func status(_ detail: ToolDetail?) -> String {
        guard let detail else { return "" }
        if detail.wasInterrupted { return String(localized: "interrupted") }
        return detail.success ? String(localized: "completed") : String(localized: "replying")
    }
}
