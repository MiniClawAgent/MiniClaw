import Foundation

/// 斜杠命令动作的**唯一执行点**：界面只把命令交给它，不自己拼服务调用。
@MainActor
enum ChatCommandActions {
    static func handle(_ command: SlashCommandItem, session: ChatSession) {
        switch command.id {
        case "clear":
            ConversationLifecycle.shared.clear(conversationID: session.id)
            SessionManager.shared.removeAllMessages(from: session)
            ConversationRuntimeStore.shared.set(session, to: .completed, reason: "chat.clear")
            session.updatedAt = Date()
            SessionManager.shared.persist(session)

        case "compact":
            // 只预约，真正压缩在下一轮 run 前置阶段消费。
            AppState.shared?.pendingManualCompact.insert(session.id)
            let indicator = ChatMessage(role: .system,
                                        content: String(localized: "compact_scheduled_indicator"))
            indicator.session = session
            session.messages.append(indicator)
            SessionManager.shared.persist(session)

        case "memory":
            // 读真实设置取反，不信任命令项里的占位值。
            var memory = SettingsStore.shared.settings.memory
            memory.isEnabled.toggle()
            SettingsStore.shared.set(memory, domain: .memory, summary: "slash_command_toggled")

        case "thinking":
            // 面板点具体档位用 thinkingLevel；直接发 /thinking 则在 off/low 间翻转。
            session.thinkingLevel = command.thinkingLevel
                ?? (session.thinkingLevel == "off" ? "low" : "off")
            SessionManager.shared.persist(session)

        default:
            break
        }
    }
}
