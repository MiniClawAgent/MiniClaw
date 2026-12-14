import SwiftUI

/// 最小输入栏：只负责取文字并提交，发送逻辑全部走 `ChatSendPipeline`。
/// 焦点由外层 `@FocusState` 单一持有；下滑手势与点外面共用同一个收键盘入口。
struct ChatInputBar: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    let onDismissKeyboard: () -> Void
    /// 命令列表与选中回调由外层提供，输入栏只负责触发与展示。
    let commands: [SlashCommandItem]
    let onSlashCommand: (SlashCommandItem) -> Void
    let onPickAttachments: () -> Void
    /// 返回 true 才清空输入框：发送失败时文字必须留着。
    let onSend: (String) -> Bool

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onPickAttachments) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color(.secondarySystemBackground), in: Circle())
            }
            .buttonStyle(.plain)
            TextField(String(localized: "type_a_message"), text: $text)
                .font(.body)
                .lineLimit(1)
                .submitLabel(.send)
                .focused(focus)
                .onSubmit(send)
            sendButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: ChatLayoutMetrics.inputBarHeight)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .gesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.height > 40 { onDismissKeyboard() }
        })
        .overlay(alignment: .bottom) {
            if slashTriggerIndex != nil {
                SlashCommandOverlay(filter: slashFilter, commands: commands,
                                    onSelect: onSlashCommand)
                    .padding(.horizontal, ChatLayoutMetrics.horizontalInset)
                    .padding(.bottom, ChatLayoutMetrics.inputBarHeight + 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.15), value: slashTriggerIndex != nil)
    }

    /// 最后一个 "/" 之后没有空格即触发面板；任意位置输入 "/" 都开，删掉即关。
    private var slashTriggerIndex: String.Index? {
        guard let index = text.lastIndex(of: "/") else { return nil }
        let after = text[text.index(after: index)...]
        return after.contains(" ") ? nil : index
    }

    private var slashFilter: String {
        guard let index = slashTriggerIndex else { return "" }
        return String(text[text.index(after: index)...]).lowercased()
    }

    private var sendButton: some View {
        Button(action: send) {
            Image(systemName: "arrow.up")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(trimmed.isEmpty ? Color(.quaternaryLabel) : Color(uiColor: ChatLayoutMetrics.accentColor))
                .frame(width: 34, height: 34)
                .background(Color(.secondarySystemBackground), in: Circle())
        }
        .disabled(trimmed.isEmpty)
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        if onSend(trimmed) { text = "" }
    }
}
