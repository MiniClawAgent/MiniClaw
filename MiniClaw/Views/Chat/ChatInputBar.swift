import SwiftUI

/// 最小输入栏：只负责取文字并提交，发送逻辑全部走 `ChatSendPipeline`。
/// 视觉沿用旧 UI 的磨砂圆角条 + 34pt 圆形发送键。
struct ChatInputBar: View {
    @Binding var text: String
    let onSend: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            TextField(String(localized: "type_a_message"), text: $text)
                .font(.body)
                .lineLimit(1)
                .submitLabel(.send)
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
