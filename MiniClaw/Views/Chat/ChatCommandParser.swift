import Foundation

/// 斜杠命令解析的**唯一规则源**：内置命令匹配、技能指令剥离、思考档位表。
enum ChatCommandParser {
    /// 档位顺序与旧版一致（low → max）。
    static let thinkingLevels: [(id: String, label: String)] = [
        ("low", String(localized: "level_low")),
        ("medium", String(localized: "level_medium")),
        ("high", String(localized: "high")),
        ("xhigh", String(localized: "very_high")),
        ("max", String(localized: "level_extreme"))
    ]

    /// 内置命令优先于技能：body 等于命令 id 或以 "id " 开头即命中，参数忽略。
    /// 命令表由外层注入（thinking 支持态/档位是动态的，静态默认表恒为 disabled）。
    static func builtinCommand(matching text: String,
                               in commands: [SlashCommandItem]) -> SlashCommandItem? {
        guard text.hasPrefix("/") else { return nil }
        let body = String(text.dropFirst())
        return commands.first {
            body == $0.id || body.hasPrefix($0.id + " ")
        }
    }

    /// `/技能名 任务` → (技能名, 任务)；只按 ASCII 空格切一次，仅认已启用技能。
    @MainActor
    static func parseSkillCommand(_ text: String) -> (skill: String, task: String)? {
        guard text.hasPrefix("/") else { return nil }
        let body = String(text.dropFirst())
        let parts = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first, !first.isEmpty else { return nil }
        let name = String(first)
        guard SkillManager.shared.skillNames().contains(name) else { return nil }
        let task = parts.count > 1
            ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (name, task)
    }
}
