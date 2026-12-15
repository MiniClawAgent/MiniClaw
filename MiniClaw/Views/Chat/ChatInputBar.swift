import SwiftUI
import UIKit

/// 输入栏：胶囊 + 外侧圆按钮，形态参考液态玻璃风格；只负责取文字、展示附件缩略图、触发命令面板。
/// 高度由自身 GeometryReader 实测一次，同时喂给面板偏移与列表 inset（单一事实）。
struct ChatInputBar: View {
    @Binding var text: String
    @Binding var attachments: [InputAttachment]
    var focus: FocusState<Bool>.Binding
    let onDismissKeyboard: () -> Void
    /// 命令列表与选中回调由外层提供，输入栏只负责触发与展示。
    let commands: [SlashCommandItem]
    let onSlashCommand: (SlashCommandItem) -> Void
    /// 「+」处小菜单选中来源后，由外层全屏拉起对应选择器。
    let onPickAttachments: (ChatAttachmentSource) -> Void
    /// 返回 true 才清空输入框：发送失败时文字必须留着。
    let onSend: (String) -> Bool
    /// 几何事实源：实测顶边直接写入，由列表侧消费。
    let viewport: ChatViewportMetrics

    @State private var measuredHeight: CGFloat = ChatLayoutMetrics.inputBarHeight
    /// 胶囊实测高度：左侧圆按钮按它取边长，保证与输入框等高。
    @State private var pillHeight: CGFloat = ChatLayoutMetrics.inputBarHeight

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            plusMenu
            ChatGlass.apply(pill, cornerRadius: ChatLayoutMetrics.inputBarCornerRadius)
        }
        .gesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.height > 40 { onDismissKeyboard() }
        })
        .overlay(alignment: .bottom) {
            if slashTriggerIndex != nil {
                SlashCommandOverlay(filter: slashFilter, commands: commands,
                                    onSelect: onSlashCommand)
                    .padding(.horizontal, ChatLayoutMetrics.horizontalInset)
                    .padding(.bottom, measuredHeight + 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.15), value: slashTriggerIndex != nil)
        .background {
            ChatBarAnchorProbe(viewport: viewport)
        }
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: ChatInputBarHeightKey.self, value: geo.size.height)
            }
        }
        .onPreferenceChange(ChatInputBarHeightKey.self) { measuredHeight = $0 }
        .onPreferenceChange(ChatPillHeightKey.self) { height in
            pillHeight = height
        }
    }

    private struct ChatInputBarHeightKey: PreferenceKey {
        nonisolated(unsafe) static var defaultValue: CGFloat = ChatLayoutMetrics.inputBarHeight
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }

    private struct ChatPillHeightKey: PreferenceKey {
        nonisolated(unsafe) static var defaultValue: CGFloat = ChatLayoutMetrics.inputBarHeight
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }

    /// 输入胶囊：附件缩略图 + 多行文本 + 发送键，整体随内容向上扩宽。
    private var pill: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty { attachmentRow }
            HStack(alignment: .center, spacing: 6) {
                TextField(String(localized: "type_a_message"), text: $text, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...6)
                    .submitLabel(.send)
                    .focused(focus)
                    .onSubmit(send)
                sendButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: ChatLayoutMetrics.inputBarHeight)
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: ChatPillHeightKey.self, value: geo.size.height)
            }
        }
    }

    /// 「+」就地弹小菜单，不占半屏；圆按钮与胶囊共用同一个玻璃样式来源。
    private var plusMenu: some View {
        Menu {
            Button { onPickAttachments(.files) } label: {
                Label(String(localized: "files"), systemImage: "doc")
            }
            Button { onPickAttachments(.library) } label: {
                Label(String(localized: "photo_library"), systemImage: "photo")
            }
            Button { onPickAttachments(.camera) } label: {
                Label(String(localized: "take_photo"), systemImage: "camera")
            }
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
        } label: {
            ChatGlass.apply(
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: ChatLayoutMetrics.inputBarButtonSize,
                           height: ChatLayoutMetrics.inputBarButtonSize)
                    .frame(width: pillHeight, height: pillHeight),
                cornerRadius: pillHeight / 2)
        }
    }

    /// 附件在输入框内以正方形缩略图占位：图片只显图，文件显名称+格式，右上角删除。
    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
                ForEach(attachments) { attachment in
                    thumbnail(attachment)
                }
            }
        }
        .frame(height: ChatLayoutMetrics.attachmentThumbnailSize + 6)
    }

    private func thumbnail(_ attachment: InputAttachment) -> some View {
        let side = ChatLayoutMetrics.attachmentThumbnailSize
        return ZStack(alignment: .topTrailing) {
            Group {
                if attachment.kind == .image,
                   let image = UIImage(contentsOfFile: attachment.url.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if attachment.kind == .image {
                    Image(systemName: attachment.kind.icon)
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 2) {
                        Text(attachment.fileName)
                            .font(.system(size: 9))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        Text(attachment.url.pathExtension.uppercased())
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 3)
                }
            }
            .frame(width: side, height: side)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            Button {
                ChatAttachmentStore.remove(attachment)
                attachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.red)
                    .background(Circle().fill(Color(.systemBackground)))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
        }
        .frame(width: side + 5, height: side + 5)
    }

    private var sendButton: some View {
        Button(action: send) {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(trimmed.isEmpty ? Color(.quaternaryLabel) : Color(uiColor: ChatLayoutMetrics.accentColor))
                .frame(width: 30, height: 30)
                .background(Color(.secondarySystemBackground), in: Circle())
        }
        .disabled(trimmed.isEmpty)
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

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        if onSend(trimmed) { text = "" }
    }
}
