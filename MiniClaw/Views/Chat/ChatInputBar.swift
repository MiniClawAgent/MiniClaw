import SwiftUI

/// 最小输入栏：只负责取文字并提交，发送逻辑全部走 `ChatSendPipeline`。
/// 焦点由外层 `@FocusState` 单一持有；下滑手势与点外面共用同一个收键盘入口。
struct ChatInputBar: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    let onDismissKeyboard: () -> Void
    let onSend: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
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
        onSend(trimmed)
        text = ""
    }
}
