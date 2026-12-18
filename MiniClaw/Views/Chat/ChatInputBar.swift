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
    /// 当前活跃回复的 runtime；nil = 空闲。主按钮四态的唯一事实源。
    let runtime: ChatSessionRuntime?
    let onPause: () -> Void
    let onResume: () -> Void
    let onStop: () -> Void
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
                    // [S94] 面板与输入栏整体同宽（含左侧 + 按钮）：外层 ChatView 已有
                    // horizontalInset(16)，这里之前又加了一层 16，左右各短 16pt。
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

    @ViewBuilder
    private var sendButton: some View {
        if let runtime {
            ChatRuntimePrimaryButton(runtime: runtime, trimmed: trimmed, action: send,
                                      onPause: onPause, onResume: onResume, onStop: onStop)
        } else {
            ChatIdlePrimaryButton(trimmed: trimmed, action: send)
        }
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


// MARK: - 输入栏主按钮四态（S61 第一档7）

/// 空闲态：只有「发送」一种动作（空文本禁用）。
private struct ChatIdlePrimaryButton: View {
    let trimmed: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(trimmed.isEmpty ? Color(.quaternaryLabel) : Color(uiColor: ChatLayoutMetrics.accentColor))
                .frame(width: 30, height: 30)
                .background(Color(.secondarySystemBackground), in: Circle())
        }
        .disabled(trimmed.isEmpty)
    }
}

/// 运行态主按钮：回复中空文本=软暂停(stop.fill)、已暂停空文本=继续(play.fill)、
/// 非空文本=发送（ChatSendPipeline 负责入队）；长按停止（硬停止）。
/// 单独成 View 是为了只观察 runtime.phase（@ObservedObject），不让流式内容刷新整个输入栏。
private struct ChatRuntimePrimaryButton: View {
    @ObservedObject var runtime: ChatSessionRuntime
    let trimmed: String
    let action: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onStop: () -> Void

    private var isEmpty: Bool { trimmed.isEmpty }
    private var busy: Bool { runtime.isPaused || runtime.isResponding }

    private var primaryAction: () -> Void {
        if runtime.isPaused { return isEmpty ? onResume : action }
        if runtime.isResponding { return isEmpty ? onPause : action }
        return action
    }

    private var disabled: Bool { !busy && isEmpty }

    var body: some View {
        Button(action: primaryAction) { label }
            .disabled(disabled)
            .buttonStyle(.plain)
            .contextMenu {
                if busy {
                    Button(role: .destructive) { onStop() } label: {
                        Label(String(localized: "stop_generation"), systemImage: "stop.circle")
                    }
                }
            }
            .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        if runtime.isPaused { return isEmpty ? String(localized: "resume_generation") : String(localized: "send") }
        if runtime.isResponding { return isEmpty ? String(localized: "pause_generation") : String(localized: "send") }
        return String(localized: "send")
    }

    @ViewBuilder private var label: some View {
        if runtime.isPaused && isEmpty {
            Image(systemName: "play.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color(uiColor: ChatLayoutMetrics.accentColor), in: Circle())
        } else if runtime.isResponding && isEmpty {
            Image(systemName: "stop.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.yellow)
                .frame(width: 30, height: 30)
                .background(Color(.secondarySystemBackground), in: Circle())
        } else {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(isEmpty ? Color(.quaternaryLabel) : Color(uiColor: ChatLayoutMetrics.accentColor))
                .frame(width: 30, height: 30)
                .background(Color(.secondarySystemBackground), in: Circle())
        }
    }
}
