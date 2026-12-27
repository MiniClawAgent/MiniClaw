import SwiftUI
import UIKit
import Combine

/// [MCL] 远程会话复用输入栏时的轻量运行态；本机仍由 ChatSessionRuntime 驱动。
enum ChatInputRunPhase: Equatable {
    case idle
    case responding
    case paused
}

/// 输入栏：一块玻璃胶囊，形态参考液态玻璃风格；只负责取文字、展示附件缩略图、触发命令面板。
/// 聚焦（或下方附件面板打开）时变两行：第一行输入内容，第二行附件按钮 + 发送键。
/// 高度由自身 GeometryReader 实测一次，同时喂给面板偏移与列表 inset（单一事实）。
struct ChatInputBar: View {
    @Binding var text: String
    @Binding var attachments: [InputAttachment]
    var focus: FocusState<Bool>.Binding
    let onDismissKeyboard: () -> Void
    /// 命令列表与选中回调由外层提供，输入栏只负责触发与展示。
    let commands: [SlashCommandItem]
    let onSlashCommand: (SlashCommandItem) -> Void
    /// [S103] 开发者选项：新「双行输入 + 与键盘等高等附件面板」实验开关。
    /// false（默认）时保持 S94 的正常输入形态：单行胶囊 + 外置「+」小菜单。
    let usesExperimentalInput: Bool
    /// 旧版「+」小菜单选中来源后，由外层全屏拉起对应选择器。
    let onPickAttachments: (ChatAttachmentSource) -> Void
    /// 键盘/附件面板激活时输入框展开为两行（第一行文字，第二行按钮）。
    let isExpanded: Bool
    let isAttachmentPanelShown: Bool
    /// 第二行的「+」：由外层打开/收起附件选择面板（面板与键盘等高）。
    let onToggleAttachmentPanel: () -> Void
    /// 返回 true 才清空输入框：发送失败时文字必须留着。
    let onSend: (String) -> Bool
    /// 当前活跃回复的 runtime；nil = 空闲。主按钮四态 + 占位文案的唯一事实源。
    let runtime: ChatSessionRuntime?
    /// [S143] 占位文案的显示镜像：runtime 是可选（不能直接 @ObservedObject），
    /// 由 runtime.objectWillChange 触发更新，避免整个 TextField 换分支丢焦点。
    @State private var inputPlaceholder: String = String(localized: "type_a_message")
    let onPause: () -> Void
    let onResume: () -> Void
    let onStop: () -> Void
    /// 几何事实源：实测顶边直接写入，由列表侧消费。
    let viewport: ChatViewportMetrics

    /// [S166] 语音听写（开发者选项 `dev.voiceInput` 控制是否启用）。
    let voiceInput: VoiceDictationController
    let voiceInputEnabled: Bool
    let onVoicePress: () -> Void
    let onVoiceRelease: () -> Void
    let onVoiceFinish: () -> Void
    let onVoiceCancel: () -> Void
    /// 远程会话等没有 ChatSessionRuntime 的宿主可传入自己的运行态。
    var runPhase: ChatInputRunPhase? = nil

    /// S173：SwiftUI LongPressGesture 在 simultaneousGesture 下点击就会提前识别（minimumDuration
    /// 0.5 也拦不住）。自己用 DragGesture(minimumDistance:0) 观察按下/移动/抬起，再用 0.35s
    /// Task 计时确认；点击不足 0.35s 只让 TextField 聚焦、不进入语音。
    @State private var voicePressStarted = false
    @State private var voicePressTriggered = false
    @State private var voicePressRejected = false
    @State private var voicePressToken = 0

    /// 旧版外置圆按钮按胶囊高度取边长。
    @State private var pillHeight: CGFloat = ChatLayoutMetrics.inputBarHeight
    /// 设置→通用→「回车发送」即时生效（SettingsStore 是唯一源）。
    @ObservedObject private var settingsStore = SettingsStore.shared

    var body: some View {
        inputSurface
        .gesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.height > 40 { onDismissKeyboard() }
        })
        .overlay(alignment: .bottom) {
            if slashTriggerIndex != nil {
                GeometryReader { geo in
                    // [S112] alignmentGuide 版本在真实 overlay 里把方向搞反（面板顶贴到输入栏顶、
                    // 整个盖下来）。改用最直白的几何：GeometryReader 的 height 就是输入栏当前
                    // 实测高度（单行/双行/附件/多行文字自动跟上），把底对齐的 VStack 整体上移
                    // height+8 → 面板底边恒在输入栏顶上方 8pt。
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        SlashCommandOverlay(filter: slashFilter, commands: commands,
                                            onSelect: onSlashCommand)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
                    .offset(y: -(geo.size.height + 8))
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.15), value: slashTriggerIndex != nil)
        .background {
            ChatBarAnchorProbe(viewport: viewport)
        }
        .onPreferenceChange(ChatPillHeightKey.self) { pillHeight = $0 }
        .onAppear { refreshInputPlaceholder() }
        .onDisappear {
            voicePressToken &+= 1
            voicePressStarted = false
            voicePressTriggered = false
            voicePressRejected = false
        }
        .onChange(of: runtime?.phase) { _ in refreshInputPlaceholder() }
        .onChange(of: runPhase) { _ in refreshInputPlaceholder() }
        .onReceive(runtime?.objectWillChange.eraseToAnyPublisher()
                   ?? Empty<Void, Never>().eraseToAnyPublisher()) { _ in
            // ObservableObject.objectWillChange 在 @Published 写入前同步发出，下一轮再读才是新 phase。
            DispatchQueue.main.async { refreshInputPlaceholder() }
        }
    }

    private struct ChatPillHeightKey: PreferenceKey {
        nonisolated(unsafe) static var defaultValue: CGFloat = ChatLayoutMetrics.inputBarHeight
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }

    @ViewBuilder
    private var inputSurface: some View {
        if usesExperimentalInput {
            ChatGlass.apply(experimentalPill, cornerRadius: ChatLayoutMetrics.inputBarCornerRadius)
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                plusMenu
                ChatGlass.apply(legacyPill, cornerRadius: ChatLayoutMetrics.inputBarCornerRadius)
            }
        }
    }

    /// 默认（旧）输入胶囊：附件缩略图 + 多行文本 + 发送键。
    private var legacyPill: some View {
        VStack(spacing: 8) {
            if !regularAttachments.isEmpty { attachmentRow }
            HStack(alignment: .center, spacing: 6) {
                messageFieldArea
                if !showsVoicePanel { sendButton }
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

    /// 旧版「+」小菜单：文件 / 照片 / 拍照；不占半屏。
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

    /// 实验输入胶囊：附件缩略图 → 第一行文本 →（聚焦时）第二行「+ … 发送」。
    /// TextField 保持同一结构身份，展开/收起只增减同级按钮，不会重建输入框丢焦点。
    private var experimentalPill: some View {
        VStack(spacing: 8) {
            if !regularAttachments.isEmpty { attachmentRow }
            HStack(alignment: .center, spacing: 6) {
                messageFieldArea
                if !isExpanded && !showsVoicePanel { sendButton }
            }
            if isExpanded && !showsVoicePanel {
                HStack(alignment: .center, spacing: 8) {
                    attachmentButton
                    Spacer(minLength: 0)
                    sendButton
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: ChatLayoutMetrics.inputBarHeight)
    }

    /// 语音手势必须挂在稳定的容器上：长按开始后 messageField 会从 TextField 换成
    /// voicePanel（结构身份变了），若把手势挂在 TextField 本体，抬手时 onEnded 会被取消。
    ///
    /// 用 simultaneousGesture 而不是 highPriorityGesture：后者的优先级会压过 TextField
    /// 的单击聚焦和 voicePanel 的 Button（S168 完成按钮失效；S169 单击输入框无法唤起键盘，
    /// 只能被长按识别抢先）。simultaneous 允许下层的聚焦/选择/按钮手势同时工作；
    /// 按住 0.35s（自管计时）后我们立即收键盘并替换为 voicePanel，系统文本选择菜单也就没有机会展开。
    @ViewBuilder
    private var messageFieldArea: some View {
        // [S183] 输入框里已有待发送原声时，这一行是播放/删除控件，不能再被长按语音手势抢走。
        if voiceInputEnabled && voiceInputAttachments.isEmpty {
            messageFieldContainer.simultaneousGesture(voicePressGesture)
        } else {
            messageFieldContainer
        }
    }

    private var messageFieldContainer: some View {
        ZStack(alignment: .leading) { messageField }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var messageField: some View {
        if showsVoicePanel {
            voicePanel
        } else if !voiceInputAttachments.isEmpty {
            // [S183] 原生语音属于输入内容：就在输入框这一行里显示音波、播放、进度和删除，
            // 不再在 TextField 上方另起一行灰卡片；外层仍是同一个 ChatGlass 液态玻璃胶囊。
            voiceInputInlineView
        } else {
            messageTextField(enterToSend: settingsStore.settings.chat.enterToSend)
        }
    }

    private func messageTextField(enterToSend: Bool) -> some View {
        TextField(inputPlaceholder, text: $text,
                  axis: enterToSend ? .horizontal : .vertical)
            .font(.body)
            .lineLimit(enterToSend ? 1...1 : 1...6)
            .submitLabel(enterToSend ? .send : .return)
            .focused(focus)
            .onSubmit { if enterToSend { send() } }
            // [S175] 折叠态（无键盘/附件面板）不让 TextField 自己收到长按 —— 否则系统
            // 复制粘贴菜单会先弹、之后才触发语音。命中落到外层 messageFieldContainer 的
            // 自管手势：短按在 onEnded 里主动聚焦；长按 0.35s 进语音。展开态恢复 TextField
            // 原生命中，长按就是系统的选字/复制粘贴菜单，不会抢成语音。
            .allowsHitTesting(!voiceInputEnabled || isExpanded)
    }

    private var voicePressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if voicePressRejected { return }
                if !voicePressStarted {
                    guard VoiceInputEntryPolicy.allowsLongPress(
                        voiceInputEnabled: voiceInputEnabled,
                        isInputExpanded: isExpanded,
                        voiceIsActive: voiceInput.phase != .idle
                    ) else {
                        // [S176] 这一摸从头到尾都不算语音手势：比如手指在语音面板的叉/勾按钮上，
                        // 或者输入框已经展开。必须记住 rejected 到 onEnded，不能让 cancel()
                        // 把 phase 清成 idle 后，同一摸的后续 onChanged 又通过条件、onEnded 聚焦。
                        voicePressRejected = true
                        return
                    }
                    voicePressStarted = true
                    voicePressTriggered = false
                    let token = voicePressToken &+ 1
                    voicePressToken = token
                    AppLogger.shared.info("[Voice] press start", category: "Voice")
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled,
                              voicePressToken == token,
                              voicePressStarted, !voicePressTriggered,
                              voiceInputEnabled, !showsVoicePanel else { return }
                        voicePressTriggered = true
                        AppLogger.shared.info("[Voice] press recognized 0.35s", category: "Voice")
                        onVoicePress()
                    }
                    return
                }
                // 已触发语音后手指之后的移动不影响；未触发前滑出 30pt 则放弃本次长按（如选字）。
                if !voicePressTriggered {
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if dx * dx + dy * dy > 30 * 30 {
                        voicePressToken &+= 1
                        voicePressStarted = false
                        voicePressRejected = true
                    }
                }
            }
            .onEnded { _ in
                let wasStarted = voicePressStarted
                let wasTriggered = voicePressTriggered
                let wasRejected = voicePressRejected
                voicePressToken &+= 1
                voicePressStarted = false
                voicePressTriggered = false
                voicePressRejected = false
                if wasTriggered {
                    if voiceInputEnabled { onVoiceRelease() }
                } else if wasStarted, !wasRejected, !showsVoicePanel, voiceInputEnabled, !isExpanded {
                    // [S176] 只有从折叠态 TextField 起手的短按才代为聚焦。
                    // 点语音面板上的叉/勾按钮时 wasStarted=false；若 X 的 cancel 先把 phase
                    // 清成 idle，旧条件会在 onEnded 里再把 focus 设 true → 键盘弹出来。
                    focus.wrappedValue = true
                }
            }
    }

    private var showsVoicePanel: Bool {
        voiceInputEnabled && voiceInput.phase != .idle
    }

    private var voiceStatusText: String {
        switch voiceInput.phase {
        case .requestingPermission: return String(localized: "voice_input_preparing")
        case .listening:
            return String(localized: voiceInput.isRecordingRawAudio ? "voice_input_recording" : "voice_input_listening")
        case .finishing: return String(localized: "voice_input_finishing")
        case .failed(let message): return message
        case .idle: return ""
        }
    }

    @ViewBuilder
    private var voiceStatusIcon: some View {
        if case .listening = voiceInput.phase {
            VoiceAudioWaveform(levels: voiceInput.audioLevels)
        } else if case .failed = voiceInput.phase {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.orange)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private var voiceStatusRow: some View {
        HStack(spacing: 8) {
            voiceStatusIcon
            Text(voiceStatusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            // [S189] 仅原生音频录音显示计时；文本听写（Apple/API ASR）不显示时间，
            // 因为它最终会变成文字内容。
            if voiceInput.isRecordingRawAudio, let startedAt = voiceInput.startedAt,
               case .listening = voiceInput.phase {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.audioDurationText(context.date.timeIntervalSince(startedAt)))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func audioDurationText(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    /// [S179] 面板顶部展示「输入框已有草稿 + 本次语音转写」的合成预览。
    /// 必须和完成时 `VoiceTranscriptComposer.append(spoken,to:inputText)` 用同一口径，
    /// 这样长按已有内容进语音时，草稿立刻出现在面板里，而不会变成空的小面板；
    /// 完成回填也不会丢/重复草稿。
    private var voicePanelText: String {
        VoiceTranscriptComposer.append(voiceInput.transcript, to: text)
    }

    /// S169：识别文案放上排主位；「正在听…」等状态置下排。
    /// [S177] 叉/勾固定在最下面一行的右侧（像文字输入的发送键一样锚在右下角），
    /// 不再塞进转写那一行跟着多行文字上下跑。转写变长只向上长高；按钮位置不动。
    @ViewBuilder
    private var voicePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !voicePanelText.isEmpty {
                Text(voicePanelText)
                    .font(.body)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .center, spacing: 8) {
                voiceStatusRow
                Spacer(minLength: 4)
                // [S176] 叉在左、完成在右；完成改成与发送键同规格的 30×30 圆形勾号（无文字）。
                Button {
                    // [S178] 按钮 action 通常先于同一摸的 DragGesture.onChanged 执行：
                    // cancel() 把 phase 清 idle 后，迟到的 onChanged 会重新通过入口条件，
                    // onEnded 又把 focus 设 true → 键盘弹出。先标 rejected 到 onEnded，
                    // 这次「点叉」从头到尾都不再被当成长按/短按输入框的手势。
                    voicePressRejected = true
                    onVoiceCancel()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(String(localized: "voice_input_cancel")))
                if case .listening = voiceInput.phase {
                    Button {
                        // [S183] 原生音频结束后输入栏要立刻收成单行语音输入；这一次点勾的迟到
                        // DragGesture.onChanged 不能再把焦点抢回来（否则又展开成两行）。
                        if voiceInput.isRecordingRawAudio { voicePressRejected = true }
                        onVoiceFinish()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color(uiColor: ChatLayoutMetrics.accentColor))
                            .frame(width: 30, height: 30)
                            .background(Color(.secondarySystemBackground), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(String(localized: "voice_input_finish")))
                }
            }
        }
        // [S184] 不要加 padding：普通输入行的 HStack 高度就是发送键 30pt。
        // voicePanel 的按钮行同为 30pt，之前多出的 `.padding(.vertical, 2)` 把
        // 输入胶囊从 46 撑到 50，底边锚定 → 整个消息区被顶高 4pt（3x=12px）。
        // minHeight 锁 30：requestingPermission/finishing 无 30pt 勾按钮时也不变矮。
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 30)
    }

    /// [S143] 占位文案随对话状态变化（恢复旧版语义）：
    /// 回复中=可继续输入进队列；已暂停=输入并发送以加入队列；空闲=普通提示。
    private var messageFieldPlaceholder: String {
        switch activeRunPhase {
        case .paused:
            return String(localized: "paused_type_a_message_and_tap_send_to_join_the_queue")
        case .responding:
            return String(localized: "the_agent_is_replying_you_can_keep_typing_to_queue_more_messages")
        case .idle:
            return String(localized: "type_a_message")
        }
    }

    private var activeRunPhase: ChatInputRunPhase {
        if let runtime {
            if runtime.isPaused { return .paused }
            if runtime.isResponding { return .responding }
            return .idle
        }
        return runPhase ?? .idle
    }

    private func refreshInputPlaceholder() {
        let next = messageFieldPlaceholder
        if inputPlaceholder != next { inputPlaceholder = next }
    }

    /// 第二行的附件按钮：不做外置圆按钮，直接放进输入框；面板打开时变 x（再点回键盘）。
    private var attachmentButton: some View {
        Button(action: onToggleAttachmentPanel) {
            Image(systemName: isAttachmentPanelShown ? "xmark" : "plus")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(String(localized: "attachments")))
    }

    /// 附件在输入框内以正方形缩略图占位：图片只显图，文件显名称+格式，右上角删除。
    private var regularAttachments: [InputAttachment] {
        attachments.filter { !$0.isVoiceInput }
    }

    private var voiceInputAttachments: [InputAttachment] {
        attachments.filter(\.isVoiceInput)
    }

    /// [S183] 待发送原生语音的单行内联输入视图。外层 ChatGlass 就是它的玻璃胶囊，
    /// 不再另铺灰底/卡片；发送按钮与外层布局完全不改。
    private var voiceInputInlineView: some View {
        VStack(spacing: 4) {
            ForEach(voiceInputAttachments) { attachment in
                VoiceInputInlineAudioRow(attachment: attachment) {
                    VoiceAudioMessagePlayer.shared.stop()
                    ChatAttachmentStore.remove(attachment)
                    attachments.removeAll { $0.id == attachment.id }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
                ForEach(regularAttachments) { attachment in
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
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 2) {
                        Text(attachment.fileName)
                            .font(.system(size: 11))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        Text(attachment.url.pathExtension.uppercased())
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .frame(width: side, height: side)
            .background(Color(.secondarySystemBackground))
            // [S115] 与下方最近照片缩略图同圆角（14），同尺寸 78pt。
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                ChatAttachmentStore.remove(attachment)
                attachments.removeAll { $0.id == attachment.id }
            } label: {
                // [S115] 与下方 PhotoAssetTile 的蓝色选中勾完全同规格：22pt semibold
                // + padding(5)，放 topTrailing 不额外 offset。原来 16pt+offset(5,-5)
                // 又小又漂，唐唐要求改齐。
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .red)
                    .padding(5)
            }
            .buttonStyle(.plain)
        }
        .frame(width: side, height: side)
    }

    @ViewBuilder
    private var sendButton: some View {
        if let runtime {
            ChatRuntimePrimaryButton(runtime: runtime, hasContent: hasSendableContent, action: send,
                                      onPause: onPause, onResume: onResume, onStop: onStop)
        } else if runPhase != nil {
            ChatPhasePrimaryButton(phase: runPhase ?? .idle, hasContent: hasSendableContent, action: send,
                                   onPause: onPause, onResume: onResume, onStop: onStop)
        } else {
            ChatIdlePrimaryButton(hasContent: hasSendableContent, action: send)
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

    /// [S180] 空文字但有附件（例如原生音频）也能点发送；按钮启用/高亮只认这一处。
    private var hasSendableContent: Bool {
        !trimmed.isEmpty || !attachments.isEmpty
    }

    private func send() {
        guard hasSendableContent else { return }
        if onSend(trimmed) { text = "" }
    }
}


/// [S183] 输入框内的单行原生语音（播放/进度/时间/删除）。它的背景就是外层 ChatGlass，
/// 不走灰底卡片；发送键仍由外层 HStack 的 sendButton 原地提供。
@MainActor
private struct VoiceInputInlineAudioRow: View {
    let attachment: InputAttachment
    let onRemove: () -> Void

    @ObservedObject private var player = VoiceAudioMessagePlayer.shared

    private var isCurrent: Bool { player.playingURL == attachment.url }
    private var isPlaying: Bool { isCurrent && player.isPlaying }
    private var progress: Double {
        guard isCurrent, player.duration > 0 else { return 0 }
        return min(1, max(0, player.currentTime / player.duration))
    }
    private var timeText: String {
        // [S199] 未播放也直接显示「0:00 / 总时长」；当前时间 + 总时长始终同屏。
        guard let total = player.totalDuration(for: attachment.url), total > 0 else { return "" }
        let elapsed = isCurrent ? player.currentTime : 0
        return VoiceAudioTimeFormat.progress(current: elapsed, total: total)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { player.toggle(url: attachment.url) } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(uiColor: ChatLayoutMetrics.accentColor))
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(String(localized: "voice_message")))

            Text(String(localized: "voice_message"))
                .font(.body)
                .lineLimit(1)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(Color(uiColor: ChatLayoutMetrics.accentColor))
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(minWidth: 18, maxWidth: .infinity)
            .frame(height: 3)

            if !timeText.isEmpty {
                Text(timeText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(String(localized: "voice_input_cancel")))
        }
        .frame(minHeight: 28)
        .contentShape(Rectangle())
    }
}

/// [S176] 真实麦克风 RMS 驱动的波形条（最近 12 帧 × 50ms，约 0.6s 时间窗）。
/// 不是静止 SF Symbol；电平来自 SpeechAudioTapSink 的 PCM 计算。
private struct VoiceAudioWaveform: View {
    let levels: [CGFloat]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule(style: .continuous)
                    .fill(Color(uiColor: ChatLayoutMetrics.accentColor))
                    .frame(width: 2.5, height: max(2.5, 2.5 + 15 * level))
            }
        }
        .frame(width: 56, height: 18)
        .animation(.linear(duration: 0.06), value: levels)
        .accessibilityHidden(true)
    }
}

// MARK: - 输入栏主按钮四态（S61 第一档7）

/// 空闲态：只有「发送」一种动作（空文本且无附件禁用）。
private struct ChatIdlePrimaryButton: View {
    let hasContent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(hasContent ? Color(uiColor: ChatLayoutMetrics.accentColor) : Color(.quaternaryLabel))
                .frame(width: 30, height: 30)
                .background(Color(.secondarySystemBackground), in: Circle())
        }
        .disabled(!hasContent)
    }
}

/// 运行态主按钮：回复中空文本=软暂停(stop.fill)、已暂停空文本=继续(play.fill)、
/// 非空文本=发送（ChatSendPipeline 负责入队）；长按停止（硬停止）。
/// 单独成 View 是为了只观察 runtime.phase（@ObservedObject），不让流式内容刷新整个输入栏。
private struct ChatRuntimePrimaryButton: View {
    @ObservedObject var runtime: ChatSessionRuntime
    let hasContent: Bool
    let action: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onStop: () -> Void

    var body: some View {
        ChatPhasePrimaryButton(
            phase: runtime.isPaused ? .paused : (runtime.isResponding ? .responding : .idle),
            hasContent: hasContent, action: action,
            onPause: onPause, onResume: onResume, onStop: onStop
        )
    }
}

/// [MCL] 值类型运行态主按钮，供远程会话输入栏复用本机按钮外观与四态语义。
private struct ChatPhasePrimaryButton: View {
    let phase: ChatInputRunPhase
    let hasContent: Bool
    let action: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onStop: () -> Void

    private var isEmpty: Bool { !hasContent }
    private var busy: Bool { phase == .paused || phase == .responding }

    private var primaryAction: () -> Void {
        if phase == .paused { return isEmpty ? onResume : action }
        if phase == .responding { return isEmpty ? onPause : action }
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
        if phase == .paused { return isEmpty ? String(localized: "resume_generation") : String(localized: "send") }
        if phase == .responding { return isEmpty ? String(localized: "pause_generation") : String(localized: "send") }
        return String(localized: "send")
    }

    @ViewBuilder private var label: some View {
        if phase == .paused && isEmpty {
            Image(systemName: "play.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color(uiColor: ChatLayoutMetrics.accentColor), in: Circle())
        } else if phase == .responding && isEmpty {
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
