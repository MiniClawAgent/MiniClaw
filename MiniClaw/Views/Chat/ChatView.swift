import SwiftUI
import UIKit
import Combine

struct ChatView: View {
    /// [S121] 观察 session：modelName 等变化时才能触发上下文估算刷新。
    @ObservedObject var session: ChatSession

    @State private var inputText = ""
    /// [S142] 草稿保存防抖任务（300ms）：每次输入取消上一任务，停笔才落盘。
    @State private var draftSaveTask: Task<Void, Never>?
    /// 本视图已经为哪个会话回填过草稿（防止 sheet/fullScreen 返回重跑 onAppear 覆盖输入）。
    @State private var draftRestoredSessionID: UUID?
    /// 唯一焦点源：UIKit responder 跟随它，不再有两套焦点状态。
    @FocusState private var isInputFocused: Bool
    /// 每次发送 +1，驱动列表重建（不做隐式观察，数据流单向）。
    @State private var revision = 0
    /// [S232] 摘要生成中的预压缩锚点；与 preserveScrollRevision 一起驱动列表保留阅读位置。
    @State private var preCompactingAnchorID: UUID?
    @State private var preserveScrollRevision = -1
    @State private var showTokenUsage = false
    @State private var showSpeechOutput = false
    @State private var showFileManager = false
    /// [S236] 自动朗读 AI 回复：记录已朗读消息避免重复，Task 可随离开会话取消。
    @State private var lastAutoSpokenReplyID: UUID?
    @State private var autoReadTask: Task<Void, Never>?
    /// [S239] 流式自动朗读游标：同一 message 的 streamingContent 增量按块喂给 TTS。
    @State private var streamingSpeechMessageID: UUID?
    @State private var streamingSpeechSource = ""
    @State private var streamingSpeechConsumed = 0
    @State private var streamingSpeechPending = ""
    @State private var streamingSpeechDidEnqueue = false
    @State private var showTerminal = false
    @State private var showBrowser = false
    /// [S118] 点聊天链接时带进浏览器的 URL；普通「浏览器」入口为 nil。
    @State private var browserStartURL: URL?
    @State private var pendingAttachments: [InputAttachment] = []
    @State private var attachmentSource: ChatAttachmentSource?
    @State private var attachmentNotice: String?
    /// [S163] 复制截图成功轻提示：显示 2s，不占布局、不拦点击。
    @State private var screenshotToastVisible = false
    @State private var screenshotToastNonce = 0
    /// 底部附件选择面板（与键盘等高，键盘收起时直接出现，不参与 keyboard safe area）。
    @State private var showAttachmentPanel = false
    /// 当前键盘高度（屏幕坐标，含底部安全区），由通知观测；隐藏时为 0。
    @State private var keyboardHeight: CGFloat = 0
    /// 最近一次真实键盘高度：键盘隐藏后仍保留，供附件面板保持同一高度、同一输入框 y。
    @State private var lastKeyboardHeight: CGFloat = 0
    /// 系统键盘动画时长，只用于手动底部留白同拍动画。
    @State private var keyboardAnimationDuration: Double = 0.25
    @StateObject private var viewport = ChatViewportMetrics()
    @EnvironmentObject private var appState: AppState
    /// 设置→通用→「显示思考过程」等聊天设置即时驱动界面（SettingsStore 是唯一源）。
    @ObservedObject private var settingsStore = SettingsStore.shared
    /// [S120] AI ask_user 的等待/提交中枢；本会话有 active 提问时弹授权式对话框。
    @ObservedObject private var askUserBroker = AskUserBroker.shared
    /// [S122] 子代理头像/详情来自会话级 Store（服务层写入，UI 只读）。
    @ObservedObject private var subagentStore = SubagentStore.shared
    /// 点开的子代理对话（由 Store 取出的引用类型，详情页直接观察它做流式）。
    @State private var activeSubagentConversation: SubagentConversation?
    /// 长按待关闭确认的子代理。
    @State private var pendingRemoveSubagent: SubagentCard?
    /// [S122] 标题栏点按入口：会话标题 → 灵魂设置；模型名 → 模型管理（GroupsSettingsView）。
    @State private var showSoulSettings = false
    @State private var showModelManagement = false
    /// [S221] 实验性缩放转场：源胶囊 global frame（由 AppHeaderTitlePills 测量）；
    /// 开关打开时走自定义 UIViewController 转场，关闭仍走系统 fullScreenCover。
    @State private var headerZoomFrames: [HeaderZoomTarget: CGRect] = [:]
    @AppStorage(HeaderZoomTiming.transitionEnabledKey) private var headerZoomTransitionEnabled = HeaderZoomTiming.defaultTransitionEnabled
    /// [S143] 未配置服务商密钥时的输入栏上方引导条 → 打开服务商设置。
    @State private var showProviderSettings = false
    /// [S103] 开发者选项开关：新「双行输入 + 附件面板」实验输入形态。
    /// 默认 false → 保持 S94 的正常单行输入 + 外置「+」小菜单；只有开发者选项里打开才走新路径。
    @AppStorage("dev.attachmentPanelInput") private var usesAttachmentPanelInput = false
    /// [S166] 语音输入两个实验开关。默认关闭；验收后同一套 key/逻辑可搬去正式的语音设置页。
    @AppStorage("dev.voiceInput") private var voiceInputEnabled = false
    @AppStorage("dev.voiceInputSendOnRelease") private var voiceInputSendOnRelease = false
    /// [S180] 原生音频开关：true 不用 Apple 听写，录 WAV 走 input_audio/附件通道。
    @AppStorage("dev.voiceInputSendAudio") private var voiceInputSendAudio = false
    @StateObject private var voiceInput = VoiceDictationController()

    /// 排队队列的展示快照；配件带高度由同一组常量算，交给列表侧作为 inset 输入。
    private var queueItems: [PendingUserMessage] {
        appState.pendingUserMessages[session.id] ?? []
    }

    /// [S122] 本会话的子代理头像列表（完成/取消也常驻，直到用户长按关闭）。
    private var subagentAvatars: [SubagentCard] {
        subagentStore.avatars(for: session.id)
    }

    /// 配件带高度的**唯一规则**：VStack 中 N 个配件项 + 输入栏共有 N 个 spacing，
    /// 所以输入栏上方的带高 = N × (行高 + 间距)。与 body 的 VStack 用同一组常量。
    private var bandHeight: CGFloat {
        let visibleQueueRows = min(queueItems.count, ChatLayoutMetrics.queueMaxVisibleRows)
        let accessoryCount = visibleQueueRows
            + (attachmentNotice == nil ? 0 : 1)
            + (subagentAvatars.isEmpty ? 0 : 1)   // [S122] 子代理悬浮条与排队行同高（36pt）
            + (appState.hasAnyConfiguredProvider ? 0 : 1)   // [S143] 添加密钥引导条，同 queueRowHeight
        return CGFloat(accessoryCount)
            * (ChatLayoutMetrics.queueRowHeight + ChatLayoutMetrics.queueRowSpacing)
    }

    var body: some View {
        ZStack {
            // 背景层铺满全屏（含顶栏与底部安全区），列表穿透、控制器与 cell 均透明。
            ThemeBackground(slot: .chat)
            ChatListRepresentable(session: session, revision: revision,
                                  preCompactingAnchorID: preCompactingAnchorID,
                                  bandHeight: bandHeight, viewport: viewport,
                                  experimentalInput: usesAttachmentPanelInput,
                                  scrollToMessageID: appState.scrollToMessageID,
                                  searchQuery: appState.scrollToSearchText,
                                  onScrollTargetConsumed: {
                                      appState.scrollToMessageID = nil
                                      appState.scrollToSearchText = nil
                                  },
                                  onEditMessage: { editMessage($0) },
                                  onRetryMessage: { retryMessage($0) },
                                  onCompactAbove: { compactAbove($0) },
                                  onRerunFromHere: { retryMessage($0) },
                                  preserveScrollOnRevision: revision == preserveScrollRevision)
                .ignoresSafeArea(.container, edges: [.top, .bottom])
                .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
                // 会话切换必须重建控制器（其 session 是不可变的），否则标题切了列表还是旧会话。
                .id(session.id)
            // [S211] 放在列表上层：顶部滚动内容先被高斯模糊+会话色，再向下淡到完全透明。
            ChatHeaderBackdrop(tint: headerTintColor)
        }
        .overlay(alignment: .bottom) {
            // 输入栏外层不加任何背景：底部安全区由列表与背景层穿透。
            VStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
                if !appState.hasAnyConfiguredProvider {
                    ChatProviderKeyBanner { openProviderSettings() }
                }
                if let attachmentNotice {
                    ChatAttachmentNotice(text: attachmentNotice) { self.attachmentNotice = nil }
                }
                if !queueItems.isEmpty {
                    ChatQueueBand(items: queueItems, session: session)
                }
                // [S122] 子代理悬浮条：输入框上方、已完成也常驻的胶囊头像；点开详情、长按关闭。
                if !subagentAvatars.isEmpty {
                    subagentFloatingAvatars(subagentAvatars)
                }
                ChatInputBar(text: $inputText, attachments: $pendingAttachments,
                             focus: $isInputFocused,
                             onDismissKeyboard: dismissKeyboard,
                             commands: slashCommands,
                             onSlashCommand: handleSlashCommand,
                             usesExperimentalInput: usesAttachmentPanelInput,
                             onPickAttachments: { attachmentSource = $0 },
                             isExpanded: isInputBarExpanded,
                             isAttachmentPanelShown: isAttachmentControlActive,
                             onToggleAttachmentPanel: toggleAttachmentPanel,
                             onSend: send,
                             runtime: appState.chatRuntimes[session.id],
                             onPause: pauseGeneration,
                             onResume: resumeGeneration,
                             onStop: stopGeneration,
                             viewport: viewport,
                             voiceInput: voiceInput,
                             voiceInputEnabled: voiceInputEnabled,
                             onVoicePress: startVoiceDictation,
                             onVoiceRelease: releaseVoicePress,
                             onVoiceFinish: {
                                 AppLogger.shared.info("[Voice] tap finish button", category: "Voice")
                                 voiceInput.finish()
                             },
                             onVoiceCancel: {
                                 AppLogger.shared.info("[Voice] tap cancel button", category: "Voice")
                                 voiceInput.cancel()
                                 isInputFocused = false
                             })
                    // [S85] 提示不占高度：作为 ChatInputBar 的 overlay 画在栏下方，
                    // 不再放进外层 VStack（S80 曾因此把整个输入栏抬高约 16pt）。
                    // 键盘弹起时下方没有空白，隐藏；不参与布局、不拦截点击。
                    .overlay(alignment: .bottom) {
                        if !isInputBarExpanded {
                            Text(String(localized: "ai_generated_disclaimer"))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                // [S117] 唐唐：提示往下一个点，位于小白条与输入框之间。
                                // 17→21（下移4pt，仍在 home indicator 上方）。
                                .offset(y: 21)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .padding(.horizontal, ChatLayoutMetrics.horizontalInset)
            .padding(.bottom, 8 + bottomReserveHeight)
        }
        // [S96] 附件面板不挂 safeAreaInset（那会把 panelExtra 叠进 view.safeAreaInsets，
        // 让 currentInsets 错误地变成 400+，输入框上下乱动）。改为纯 overlay，
        // 键盘/面板两种状态共用同一个 bottomReserveHeight；ChatView 忽略系统 keyboard
        // safe area，输入框由留白顶起 → 两种态严格同一 y，切换只换下面的一块内容。
        .overlay(alignment: .bottom) {
            if usesAttachmentPanelInput && showAttachmentPanel {
                ChatAttachmentPanel(
                    selectedPhotoAssetIDs: Set(pendingAttachments.compactMap(\.sourcePhotoAssetID)),
                    onSelectSource: selectAttachmentSource,
                    onPickURLs: addSelectedPhotoURLs,
                    onDeselectAsset: deselectPhotoAsset)
                    .frame(height: attachmentPanelTotalHeight)
                    .offset(y: windowBottomSafeArea)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // [S120] ask_user 授权式弹窗：只盖当前会话；必须显式提交/跳过/超时才消失。
        // 它挂在最上层 overlay，遮住输入栏，出现时由 onChange 收掉键盘。
        .overlay {
            if let active = askUserBroker.active, active.sessionID == session.id {
                AskUserDialog(callId: active.callId, request: active.request)
                    .id(active.callId)
            }
        }
        // [S163] 复制截图成功（列表已恢复原位、无可见分页动画）后的“可去粘贴”轻提示。
        .overlay {
            if screenshotToastVisible {
                ChatGlass.apply(
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.green)
                        Text(String(localized: "screenshot_copied_paste_hint"))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11),
                    cornerRadius: 20)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .allowsHitTesting(false)
            }
        }
        .modifier(IgnoreKeyboardSafeAreaForAttachmentPanel(enabled: usesAttachmentPanelInput))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // [S211] 系统导航栏在滚动后会叠材质并留一条分界线；改用自己在上层做的模糊淡出。
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItem(placement: .navigationBarTrailing) { sessionMenu }
        }
        .sheet(isPresented: $showTokenUsage, onDismiss: { dismissKeyboardAfterSheet() }) { SessionTokenUsageView(session: session) }
        .sheet(isPresented: $showSpeechOutput, onDismiss: { dismissKeyboardAfterSheet() }) {
            NavigationStack { SpeechOutputView() }
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showFileManager, onDismiss: { dismissKeyboardAfterSheet() }) { SessionFileManagerView(sessionID: session.id) }
        // [S143] 添加密钥横幅 → 与设置页同一套 ProviderSettingsView（不另造选择界面）。
        .sheet(isPresented: $showProviderSettings) {
            NavigationStack {
                ProviderSettingsView()
                    .navigationTitle(String(localized: "providers"))
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBrowser, onDismiss: { browserStartURL = nil; dismissKeyboardAfterSheet() }) {
            BrowserView(startURL: browserStartURL).presentationDetents([.large])
        }
        // [S122] 子代理详情：底部 sheet，内容复用主会话同一套新列表渲染。
        .sheet(item: $activeSubagentConversation) { conv in
            SubagentChatView(conversation: conv, sessionID: session.id)
                .presentationDragIndicator(.visible)
                .background(Color(.systemBackground))
        }
        // [S122] 标题栏点按：会话标题 → 灵魂设置（Soul），模型名 → 模型管理（Groups）。
        .fullScreenCover(isPresented: $showSoulSettings) {
            NavigationStack { SoulSettingsView(dismissAction: { showSoulSettings = false }) }
        }
        .fullScreenCover(isPresented: $showModelManagement) {
            NavigationStack { GroupsSettingsView(dismissAction: { showModelManagement = false }) }
        }
        .fullScreenCover(isPresented: $showTerminal) {
            TerminalView(initialSessionID: session.id, initialSessionTitle: session.title)
        }
        .fullScreenCover(item: $attachmentSource, onDismiss: {
            if usesAttachmentPanelInput { isInputFocused = true }
        }) { source in
            ChatAttachmentPicker(source: source) { urls in
                pendingAttachments.append(contentsOf:
                    ChatAttachmentStore.importFiles(urls, sessionID: session.id))
            }
        }
        .onAppear {
            // [S142] 第二档草稿持久化：为该会话首次出现时回填未发送草稿。
            // 用 draftRestoredSessionID 防 sheet/fullScreen 返回重跑 onAppear 时把当前已改文本覆盖回旧草稿。
            if draftRestoredSessionID != session.id {
                draftRestoredSessionID = session.id
                inputText = PendingMessageStore.shared.loadDraft(for: session.id) ?? ""
            }
            BrowserEngineAdapter.shared.setSession(session.id)
            // [S121] 进会话：MCP 发现预热 + 无快照时估算上下文占用（选项菜单「上下文占用」数据源）。
            Task { await AgentRunService.shared.prepareContextOnSessionOpen(session) }
            // [S60 冷恢复] 必须在 drain 排队消息之前：有检查点时先认领/重建 runtime，
            // 否则队列会抢跑成全新一轮，把被杀掉的那轮续跑丢了。
            AgentRunService.shared.recoverIfNeeded(session: session)
            // 杀后台后从盘上恢复队列（内存为空才补，避免覆盖运行中的字典）。
            if appState.pendingUserMessages[session.id] == nil,
               let stored = PendingMessageStore.shared.load(for: session.id), !stored.isEmpty {
                appState.pendingUserMessages[session.id] = stored
                // 盘上恢复的队列若当前空闲，立即按 FIFO 续跑，不会挂着不动。
                if appState.chatRuntimes[session.id] == nil {
                    appState.drainPendingQueueIfNeeded(sessionID: session.id)
                }
            }
        }
        .onDisappear {
            voiceInput.cancel()
            VoiceAudioMessagePlayer.shared.stop()
            stopAutoRead()
        }
        .onChange(of: voiceInputEnabled) { enabled in
            if !enabled { voiceInput.cancel() }
        }
        // [S142] 草稿防抖：只由用户文本变化触发；300ms 后落盘（空白即清空）。
        .onChange(of: inputText) { newValue in scheduleDraftSave(newValue) }
        // [S118] 设置页改「显示思考过程」后，列表行投影必须重算（思考指示器行
        // 的显示/隐藏会改行数与高度→必须走同一 revision/rebuild 通道）。
        .onChange(of: settingsStore.settings.chat.showThinking) { _ in
            revision += 1
        }
        // [S232] 手动压缩完成 / 系统自动压缩写回 compactAnchorID 时保留当前阅读位置，
        // 让锚点消息下方的「已压缩上下文」指示器即时出现（不靠流式帧碰巧刷新）。
        .onChange(of: session.compactAnchorID) { _ in
            bumpRevisionPreservingReading()
        }
        // [S121] 换模型 = 换上下文窗口/压缩阈值 → 重算空闲态估算（有 runtime 时引擎会接管）。
        .onChange(of: session.modelName) { _ in
            Task { await AgentRunService.shared.prepareContextOnSessionOpen(session, force: true) }
        }
        // [S239] 流式正文增量：正文一出现就按句/按长度切块喂给 TTS，不等整段完成。
        .onReceive(NotificationCenter.default.publisher(for: .chatStreamingTextDidChange)) { note in
            guard let sessionID = note.object as? UUID, sessionID == session.id else { return }
            autoReadStreamingTick()
        }
        // [S236/S239] 正常完成通知：flush 最后一块；没有流式朗读过的消息走整段 fallback。
        .onReceive(NotificationCenter.default.publisher(for: .chatReplyCompleted)) { note in
            guard let sessionID = note.object as? UUID, sessionID == session.id,
                  let messageID = note.userInfo?["messageID"] as? UUID,
                  let message = session.messages.first(where: { $0.id == messageID }) else { return }
            finishAutoReadReply(message)
        }
        // [S239] 用户硬停止（status 也变 completed 但 wasStopped=true）或错误终止：停止流式 TTS 队列。
        .onChange(of: session.status) { newStatus in
            guard settingsStore.settings.speech.autoReadRepliesEnabled else { return }
            if newStatus == .error {
                stopAutoRead()
            } else if newStatus == .completed,
                      session.messages.last(where: { $0.role == .assistant })?.wasStopped == true {
                stopAutoRead()
            }
        }
        // [S120] ask_user 弹窗出现时收起键盘，避免键盘顶起弹窗；弹窗消失不抢焦点。
        .onChange(of: askUserBroker.active?.callId) { newCallId in
            if newCallId != nil, askUserBroker.active?.sessionID == session.id {
                dismissKeyboard()
            }
        }
        // [S118] 聊天文字里点链接（MiniClawOpenURLHandler.openLinksInline()==true）：
        // 带 URL 打开内置浏览器 sheet。普通 http 链接沿用 BrowserView.startURL 的新标签路径。
        // [S153] miniclaw:// 链接先按当前会话解析为实际文件 → FilePreviewPresenter 统一预览；
        // 非文件深链回落 UIApplication.open（交给 App.onOpenURL → handleDeepLink）。
        .onReceive(NotificationCenter.default.publisher(for: .miniClawOpenURLRequested)) { note in
            guard let url = note.object as? URL else { return }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                dismissKeyboard()
                browserStartURL = url
                showBrowser = true
                return
            }
            if scheme == "miniclaw" {
                if let fileURL = FileSystemManager.shared.resolveMiniClawResourceURL(
                    url.absoluteString, sessionID: session.id),
                   FileManager.default.fileExists(atPath: fileURL.path) {
                    AppLogger.shared.info("[FileOpen] OK \(url.absoluteString) resolved=\(fileURL.path)", category: "FileOpen")
                    FilePreviewPresenter.present(fileURL: fileURL)
                } else {
                    AppLogger.shared.info("[FileOpen] fallback deep link \(url.absoluteString)", category: "FileOpen")
                    UIApplication.shared.open(url)
                }
                return
            }
            if url.isFileURL { FilePreviewPresenter.present(fileURL: url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatInputAppendRequested)) { note in
            if let sid = note.userInfo?["sessionID"] as? String, sid != session.id.uuidString { return }
            guard let text = note.userInfo?["text"] as? String else { return }
            if !inputText.isEmpty { inputText += "\n" }
            inputText += text
            if let paths = note.userInfo?["attachments"] as? [String], !paths.isEmpty {
                pendingAttachments.append(contentsOf:
                    ChatAttachmentStore.restore(paths, sessionID: session.id))
            }
        }
        .task(id: attachmentNotice) {
            guard attachmentNotice != nil else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            attachmentNotice = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatScreenshotCopied)) { note in
            if let sid = note.userInfo?["sessionID"] as? UUID, sid != session.id { return }
            screenshotToastNonce &+= 1
            withAnimation(.easeOut(duration: 0.18)) { screenshotToastVisible = true }
        }
        .task(id: screenshotToastNonce) {
            guard screenshotToastVisible else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.22)) { screenshotToastVisible = false }
        }
        .onChange(of: isInputFocused) { focused in
            // [S171] 长按语音用的是 simultaneousGesture，松手后同一次触摸仍可能让 TextField
            // 的 tap 把焦点设回 true → 键盘在 voicePanel 后面弹起来（语音面板+输入法并存）。
            // 语音活跃期间，任何迟到的聚焦都立即压回 false；长按 0.35s 则先进入 voicePanel。
            if focused && voiceInput.isActive {
                AppLogger.shared.info("[Voice] suppress focus while active", category: "Voice")
                isInputFocused = false
                return
            }
            // 用户回到输入框：附件面板让位给键盘；两者底部留白相同，输入框不动。
            if focused && showAttachmentPanel {
                keyboardHeight = lastKeyboardHeight
                showAttachmentPanel = false
            }
        }
        // [S172] S171 实测：长按松手时同次触摸仍让 TextField 成为 first responder，
        // 但 FocusState 的 onChange 没收到 true（binding 没来得及变），键盘照弹；
        // 所以在键盘将要出现的那一拍直接 resign first responder（语音活跃期间）。
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            guard voiceInput.isActive else { return }
            AppLogger.shared.info("[Voice] suppress keyboard while active", category: "Voice")
            isInputFocused = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
            // [S97] 只在聊天页前台、无系统全屏选择器时采键盘高度；照片/文件选择器里
            // 的键盘/转场帧可能把 800 这种离谱高度写进 lastKeyboardHeight（日志见
            // adjBottom=800 → 输入栏被打到屏幕顶端）。附件面板态键盘在退场，也不采。
            guard usesAttachmentPanelInput, isInputFocused, attachmentSource == nil,
                  !showTerminal, !showBrowser, !showAttachmentPanel else { return }
            let height = UIScreen.main.bounds.height - value.cgRectValue.minY
            if height > 80 && height <= 480 {
                let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                // [S109] 系统时长0.38s 实测偏慢；统一 0.8×（0.30s）让输入栏/列表一起更快。
                // [S110] 唐唐觉得 0.30s 仍可再快 → 0.65×（约0.25s）。全程同一个值驱动
                // 底部留白 + 列表 offset，120Hz follow 保持。
                let effectiveDuration = max(0.18, duration * 0.65)
                keyboardAnimationDuration = effectiveDuration
                lastKeyboardHeight = height
                if abs(height - keyboardHeight) > 0.5 {
                    // [S104] 现在 44 的异常中间态已被 S101/S102/S103 的 handoff/80 容差
                    // 修掉；恢复系统时长的 withAnimation，否则键盘留白瞬间从0→340，
                    // 用户看到键盘收起非常快、展开内容回弹。
                    withAnimation(.easeOut(duration: effectiveDuration)) { keyboardHeight = height }
                }
                AppLogger.shared.info(
                    "[Keyboard] notify accept h=\(String(format: "%.0f", height))"
                        + " frameMinY=\(String(format: "%.0f", value.cgRectValue.minY))"
                        + " focused=\(isInputFocused) panel=\(showAttachmentPanel)"
                        + " dur=\(String(format: "%.2f", duration))"
                        + " eff=\(String(format: "%.2f", effectiveDuration))",
                    category: "Keyboard")
            } else if height > 480 {
                AppLogger.shared.warn(
                    "[Keyboard] notify reject h=\(String(format: "%.0f", height))"
                        + " frameMinY=\(String(format: "%.0f", value.cgRectValue.minY))"
                        + " focused=\(isInputFocused) panel=\(showAttachmentPanel)",
                    category: "Keyboard")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            // 面板态屏幕下方仍是同一高度（用 lastKeyboardHeight），这里清空不影响它。
            guard usesAttachmentPanelInput else { return }
            if keyboardHeight != 0 {
                withAnimation(.easeOut(duration: keyboardAnimationDuration)) { keyboardHeight = 0 }
            }
            // [S104] 系统键盘自带的收起键/下滑不会把 SwiftUI FocusState 置 false
            // （S103 日志多次 reserve=0 但 focus=true expanded=true），输入栏会保持
            // 两行停在底部。非面板态收起键盘时同步清焦点。
            if isInputFocused && !showAttachmentPanel { isInputFocused = false }
        }
        .onChange(of: bottomReserveHeight) { value in
            guard usesAttachmentPanelInput else { return }
            AppLogger.shared.info(
                "[Chrome] reserve=\(String(format: "%.1f", value))"
                    + " kb=\(String(format: "%.1f", keyboardHeight))"
                    + " last=\(String(format: "%.1f", lastKeyboardHeight))"
                    + " winSafe=\(String(format: "%.1f", windowBottomSafeArea))"
                    + " focus=\(isInputFocused) panel=\(showAttachmentPanel)"
                    + " expanded=\(isInputBarExpanded)",
                category: "Keyboard")
            // [S101] 去掉 withAnimation 后 barTop 只是 frame.origin 变，UIViewRepresentable
            // 的 updateUIView/layoutSubviews 不会来 → 主动现量通知滚动权威。
            DispatchQueue.main.async { viewport.renotifyAfterLayout() }
            viewport.followLayoutAnimation(duration: keyboardAnimationDuration)
        }
    }

    // MARK: - 输入栏双行 / 底部附件面板（S96）

    private var isInputBarExpanded: Bool {
        // [S103] 旧输入形态（默认）：只看 isInputFocused（同 S94）。
        guard usesAttachmentPanelInput else { return isInputFocused }
        // [S101] 从面板点 × 回键盘时 SwiftUI 会先给一帧 focus=false、panel=false
        // （后续 isInputFocused 才变 true）。此时 keyboardHeight 仍是 last=374，
        // 用它兜住展开态，不然输入栏会先缩回 46、留白掉 0 再弹回。
        return isInputFocused || showAttachmentPanel || keyboardHeight > 0
    }

    private var isAttachmentControlActive: Bool {
        showAttachmentPanel
    }

    /// 键盘或附件面板占用的底部高度：键盘高度 − 底部安全区。
    /// 两种状态共用这一个数 → 输入框顶边不变。
    private var bottomReserveHeight: CGFloat {
        guard usesAttachmentPanelInput else { return 0 }
        if showAttachmentPanel { return max(0, lastKeyboardHeight - windowBottomSafeArea) }
        if keyboardHeight > 0 { return max(0, keyboardHeight - windowBottomSafeArea) }
        return 0
    }

    /// 面板从屏幕底画到“键盘顶”的整个高度（含底部安全区，视觉上=键盘）。
    private var attachmentPanelTotalHeight: CGFloat {
        max(200, lastKeyboardHeight > 80 ? lastKeyboardHeight : (340 + windowBottomSafeArea))
    }

    private var windowBottomSafeArea: CGFloat {
        let raw = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .safeAreaInsets.bottom ?? 0
        // [S98] 转场期窗口 safeArea 也可能异常，兜底 34（16Pro 竖屏）而不是让留白算飞。
        return (raw >= 0 && raw <= 80) ? raw : 34
    }

    /// 第二行「+」：再点（此时显示为 x）收起面板并回键盘。
    private func toggleAttachmentPanel() {
        // 两种态的 bottomReserveHeight 相同，且 ChatView 已忽略 keyboard safe area，
        // 所以这里切换不会触发任何高度/位置变化，只会换掉底部内容。
        if showAttachmentPanel {
            // 切回键盘的第一步：先把 keyboardHeight 恢复为上次值，留白不从 0 开始，
            // 否则在 keyboardWillChange 到来前会有一瞬输入框落到底部。
            keyboardHeight = lastKeyboardHeight
            withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
                showAttachmentPanel = false
                isInputFocused = true
            }
        } else {
            isInputFocused = false
            withAnimation(.easeOut(duration: 0.18)) { showAttachmentPanel = true }
        }
    }

    /// 面板里点「照片 / 文件 / 相机」→ 收起面板、拉起原全屏系统选择器。
    private func selectAttachmentSource(_ source: ChatAttachmentSource) {
        showAttachmentPanel = false
        attachmentSource = source
    }

    /// 最近照片点选：由 ChatAttachmentPanel 回调 assetID + 导出的临时 URL。
    /// 已经选过的 asset 由 panel 直接回调 onDeselectAsset（不会再次 export）。
    private func addSelectedPhotoURLs(_ assetID: String, _ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var imported = ChatAttachmentStore.importFiles(urls, sessionID: session.id)
        for i in imported.indices { imported[i].sourcePhotoAssetID = assetID }
        pendingAttachments.append(contentsOf: imported)
        // [S97] 从底部面板的最近照片里选图后保持在面板里（可多选、蓝勾持续显示）；
        // 用户点 × / 点输入框 / 点外面再回键盘。
    }

    /// 再点已选中的缩略图：把对应附件从输入框移除（同一张不能多次选中）。
    private func deselectPhotoAsset(_ assetID: String) {
        let matched = pendingAttachments.filter { $0.sourcePhotoAssetID == assetID }
        for item in matched { ChatAttachmentStore.remove(item) }
        pendingAttachments.removeAll { $0.sourcePhotoAssetID == assetID }
    }

    /// 收键盘的唯一入口：点外面、下滑输入栏、发送后都走它，不等隐藏通知、不加延迟。
    private func dismissKeyboard() {
        if isInputFocused || showAttachmentPanel {
            withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
                showAttachmentPanel = false
                isInputFocused = false
            }
        }
        // [S242] 只改 FocusState 有时不立即让 UIKit 输入控件 resign（sheet 返回后键盘仍挂着）；
        // 统一补一次 resignFirstResponder，确保键盘真的收起。
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// [S242] 菜单页面关闭后兜底：若返回时键盘/焦点状态不一致，再清一次，不留悬空键盘。
    private func dismissKeyboardAfterSheet() {
        showAttachmentPanel = false
        isInputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// [S151] 占位标题显示首条用户消息前 8 字（超出才补单字符省略号）；
    /// AI 自动命名或用户手动改名的正式标题完整显示。
    private var headerTitle: String {
        func localizedDefault(_ title: String) -> String {
            title == "NewChat" ? String(localized: "new_chat_title") : title
        }
        if session.titleIsPlaceholder,
           let first = session.messages.first(where: { $0.role == .user })?.content {
            let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let prefix = String(trimmed.prefix(8))
                return trimmed.count > 8 ? prefix + "…" : prefix
            }
            // [S243] 纯语音/图片首条正文为空；占位标题（如「语音消息」）仍在 session.title，
            // 不能再拿空 content 拼出空标题，导致会话页顶栏完全不显示文字。
            return localizedDefault(session.title)
        }
        return localizedDefault(session.title)
    }

    /// [S151] 回复运行中，标题栏模型名显示本轮实际模型（session.modelName）；
    /// 其余时候显示当前配置模型。
    private var headerModelName: String {
        if session.status == .running && !session.modelName.isEmpty { return session.modelName }
        return AppState.shared?.currentModelDisplayName ?? ""
    }

    /// [S211] 顶栏渐隐的会话色：优先会话图标色，否则系统 accent。
    private var headerTintColor: Color {
        session.iconColor
            .flatMap { sanitizeSessionIconColor($0) }
            .flatMap { Color(hex: $0) } ?? .accentColor
    }

    /// [S211] 标题栏：标题/模型**上下排列**成两个独立玻璃胶囊（信息 App 的中轴结构）。
    /// [S213] 抽成 AppHeaderTitlePills，首页复用同款（字号/玻璃/点击语义一致）。
    private var header: some View {
        AppHeaderTitlePills(title: headerTitle, model: headerModelName,
                            onTitleTap: { openHeaderSettings(.soul) },
                            onModelTap: { openHeaderSettings(.model) },
                            onTitleFrame: { updateHeaderZoomFrame(.soul, $0) },
                            onModelFrame: { updateHeaderZoomFrame(.model, $0) })
    }

    private func updateHeaderZoomFrame(_ target: HeaderZoomTarget, _ frame: CGRect) {
        if headerZoomFrames[target] != frame { headerZoomFrames[target] = frame }
    }

    /// [S221] 开发者开关打开且已测到源胶囊 frame 时，用自定义「从胶囊展开/收回」转场；
    /// 否则完全沿用原来的系统全屏弹窗。
    private func openHeaderSettings(_ target: HeaderZoomTarget) {
        if headerZoomTransitionEnabled,
           let frame = headerZoomFrames[target], frame.width > 1, frame.height > 1 {
            let content: AnyView
            switch target {
            case .settings: return   // 首页设置入口专用；ChatView 不会触发。
            case .soul:
                content = AnyView(
                    NavigationStack {
                        SoulSettingsView(dismissAction: { HeaderZoomTransitionCoordinator.shared.dismiss() })
                    }
                    .environmentObject(appState))
            case .model:
                content = AnyView(
                    NavigationStack {
                        GroupsSettingsView(dismissAction: { HeaderZoomTransitionCoordinator.shared.dismiss() })
                    }
                    .environmentObject(appState))
            }
            AppLogger.shared.info("[HeaderZoom] present target=\(target) source=\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))",
                                  category: "Chat", subsystem: "Zoom")
            HeaderZoomTransitionCoordinator.shared.present(content, sourceFrame: frame)
            return
        }
        if headerZoomTransitionEnabled && headerZoomFrames[target] == nil {
            AppLogger.shared.warn("[HeaderZoom] source frame missing target=\(target) → fallback fullScreenCover",
                                  category: "Chat", subsystem: "Zoom")
        }
        switch target {
        case .settings: break
        case .soul: showSoulSettings = true
        case .model: showModelManagement = true
        }
    }

    /// 右上角菜单：只接现成页面，不放假按钮。
    private var sessionMenu: some View {
        Menu {
            if appState.chatRuntimes[session.id] != nil {
                Button(role: .destructive) { stopGeneration() } label: {
                    Label(String(localized: "stop_generation"), systemImage: "stop.circle")
                }
                Divider()
            }
            Button { dismissKeyboard(); showTokenUsage = true } label: {
                Label(String(localized: "context_usage"), systemImage: "gauge.with.needle")
            }
            // [S235] 语音输出（TTS）设置页。
            Button { dismissKeyboard(); showSpeechOutput = true } label: {
                Label(String(localized: "voice_output"), systemImage: "speaker.wave.2")
            }
            Divider()
            // [S150] 恢复会话文件管理器入口：复用 UnifiedFileBrowser（不另造浏览/预览器）。
            Button { dismissKeyboard(); showFileManager = true } label: {
                Label(String(localized: "file_management_for_the_current_session"), systemImage: "folder")
            }
            // [S90] 终端入口隐藏：不再让用户手动进终端自己输入执行内容。
            // AI 的 shell_execute 工具和终端查看页代码保留，仅去掉这个菜单入口。
            Button { dismissKeyboard(); showBrowser = true } label: {
                Label(String(localized: "browser"), systemImage: "safari")
            }
            // [S156] 渲染诊断只保留「设置 → 关于 → 开发者选项 → 渲染诊断」入口，
            // 会话右上角菜单不提供；不再保留这条快捷按钮。
        } label: {
            Image(systemName: "ellipsis")
        }
        .transaction { $0.animation = nil }
    }

    /// [S236] 正常完成的 assistant 回复自动朗读（使用与「语音输出」页同一个服务/模型槽）。
    private func autoReadReplyIfNeeded(_ message: ChatMessage) {
        guard settingsStore.settings.speech.autoReadRepliesEnabled else { return }
        guard message.id != lastAutoSpokenReplyID else { return }
        guard let text = AutoReadReplyPolicy.readableText(from: message) else { return }
        lastAutoSpokenReplyID = message.id
        let speech = settingsStore.settings.speech
        let language = SpeechOutputOptions.appleLanguage(speech.preferredLanguage)
        let rate = SpeechOutputOptions.appleSpeechRate(speech.speechRate)
        autoReadTask?.cancel()
        AppLogger.shared.info("[Voice] auto read reply message=\(message.id.uuidString.prefix(8)) chars=\(text.count)", category: "Voice")
        autoReadTask = Task { @MainActor in
            do {
                try await SpeechOutputService.shared.speak(text: text, language: language, rate: rate)
            } catch is CancellationError {
            } catch {
                AppLogger.shared.warn("[Voice] auto read failed message=\(message.id.uuidString.prefix(8)) error=\(error.localizedDescription)", category: "Voice")
            }
        }
    }

    /// [S239] 正文流式增量：从 runtime.streamingContent 取新文本，按句/40 字切块入 TTS 队列。
    private func autoReadStreamingTick() {
        guard settingsStore.settings.speech.autoReadRepliesEnabled else { return }
        guard let runtime = appState.chatRuntimes[session.id],
              let messageID = runtime.streamingMessageID else { return }
        let content = runtime.streamingContent
        if streamingSpeechMessageID != messageID {
            // 新回复开始：停掉上一段朗读/队列，重新从 0 读这条正文。
            SpeechOutputService.shared.stop()
            streamingSpeechMessageID = messageID
            streamingSpeechSource = ""
            streamingSpeechConsumed = 0
            streamingSpeechPending = ""
            streamingSpeechDidEnqueue = false
        }
        if !content.hasPrefix(streamingSpeechSource) {
            // 回滚/重试把流式正文截短或改了前缀：丢掉旧队列，重新按新内容读。
            SpeechOutputService.shared.stop()
            streamingSpeechConsumed = 0
            streamingSpeechPending = ""
            streamingSpeechDidEnqueue = false
        }
        streamingSpeechSource = content
        guard content.count > streamingSpeechConsumed else { return }
        let newText = String(content.dropFirst(streamingSpeechConsumed))
        streamingSpeechConsumed = content.count
        streamingSpeechPending += newText
        enqueueReadyStreamingSpeech(final: false)
    }

    private func enqueueReadyStreamingSpeech(final: Bool) {
        let result = SpeechStreamChunker.split(streamingSpeechPending, isFinal: final)
        streamingSpeechPending = result.remainder
        guard !result.chunks.isEmpty else { return }
        let speech = settingsStore.settings.speech
        let language = SpeechOutputOptions.appleLanguage(speech.preferredLanguage)
        let rate = SpeechOutputOptions.appleSpeechRate(speech.speechRate)
        streamingSpeechDidEnqueue = true
        AppLogger.shared.info("[Voice] auto stream chunks=\(result.chunks.count) chars=\(result.chunks.reduce(0) { $0 + $1.count })", category: "Voice")
        for chunk in result.chunks {
            SpeechOutputService.shared.enqueueStreamingSpeech(text: chunk, language: language, rate: rate)
        }
    }

    /// [S239] 正常完成：把流式尾巴 flush；若这条消息没有走过流式入队，则整段 fallback。
    private func finishAutoReadReply(_ message: ChatMessage) {
        guard settingsStore.settings.speech.autoReadRepliesEnabled else { return }
        let hadStreaming = streamingSpeechMessageID == message.id
        if hadStreaming { enqueueReadyStreamingSpeech(final: true) }
        let didStream = hadStreaming && streamingSpeechDidEnqueue
        if didStream { lastAutoSpokenReplyID = message.id }
        if hadStreaming {
            streamingSpeechMessageID = nil
            streamingSpeechSource = ""
            streamingSpeechConsumed = 0
            streamingSpeechPending = ""
            streamingSpeechDidEnqueue = false
        }
        if !didStream { autoReadReplyIfNeeded(message) }
    }

    private func stopAutoRead() {
        autoReadTask?.cancel()
        autoReadTask = nil
        streamingSpeechMessageID = nil
        streamingSpeechSource = ""
        streamingSpeechConsumed = 0
        streamingSpeechPending = ""
        streamingSpeechDidEnqueue = false
        SpeechOutputService.shared.stop()
    }

    /// 命令列表的唯一构造点：内置在前、技能按使用次数降序（SkillManager 已排好）。
    private var slashCommands: [SlashCommandItem] {
        let endpoint = AppState.shared?.resolveModelRoutingPlan(for: .main)?.endpoints.first
        let memoryOn = SettingsStore.shared.settings.memory.isEnabled
        let base: [SlashCommandItem] = SlashCommandOverlay.defaultCommands.map { cmd in
            let subtitle: String
            let kind: SlashCommandItem.SlashCommandKind
            switch cmd.id {
            case "clear":
                subtitle = String(localized: "slash_clear_subtitle")
                kind = cmd.kind
            case "compact":
                subtitle = String(localized: "slash_compact_subtitle")
                kind = cmd.kind
            case "memory":
                subtitle = String(localized: memoryOn ? "slash_memory_on" : "slash_memory_off")
                kind = .toggle(memoryOn)
            case "thinking":
                if endpoint?.supportsDeepThinking == true {
                    subtitle = String(localized: session.thinkingLevel == "off"
                                      ? "deep_thinking_off" : "deep_thinking_enabled")
                    kind = .thinkingPicker(selectedLevel: session.thinkingLevel,
                                           levels: availableThinkingLevels)
                } else {
                    subtitle = String(localized: "current_model_not_supported")
                    kind = .disabled(subtitle)
                }
            default:
                subtitle = cmd.subtitle
                kind = cmd.kind
            }
            return SlashCommandItem(id: cmd.id, icon: cmd.icon, title: cmd.title,
                                    subtitle: subtitle, kind: kind)
        }
        return base + SkillManager.shared.skillSlashCommands()
    }

    /// 思考档位按当前端点在模型目录里声明的能力裁剪，避免选出模型不支持的档位。
    private var availableThinkingLevels: [(id: String, label: String)] {
        let endpoint = AppState.shared?.resolveModelRoutingPlan(for: .main)?.endpoints.first
        let declared = endpoint.flatMap {
            PluginModelCatalog.modelCapabilities(providerType: $0.providerType,
                                                 modelID: $0.modelId)?.thinkingLevels
        } ?? []
        guard !declared.isEmpty else {
            return Array(ChatCommandParser.thinkingLevels.prefix(3))
        }
        return declared.compactMap { id in
            ChatCommandParser.thinkingLevels.first { $0.id == id }
        }
    }

    /// 面板选中：清掉 "/xxx" 残留后，动作统一交给 ChatCommandActions。
    private func handleSlashCommand(_ cmd: SlashCommandItem) {
        if let index = inputText.lastIndex(of: "/"),
           !inputText[inputText.index(after: index)...].contains(" "),
           !isInsertionKind(cmd.kind) {
            inputText = String(inputText[..<index])
        }
        switch cmd.kind {
        case .action, .toggle, .thinkingPicker:
            ChatCommandActions.handle(cmd, session: session)
            revision += 1
        case .skill(let name):
            inputText = "/\(name) "
        case .insertText(let prefix):
            inputText = prefix
        case .disabled:
            break
        }
    }

    private func isInsertionKind(_ kind: SlashCommandItem.SlashCommandKind) -> Bool {
        switch kind {
        case .insertText, .skill: return true
        default: return false
        }
    }

    /// [S142] 300ms 防抖后把未发送文本落进 PendingMessageStore（空白自动删 blob）。
    private func scheduleDraftSave(_ text: String) {
        draftSaveTask?.cancel()
        let sid = session.id
        draftSaveTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            PendingMessageStore.shared.saveDraft(text, for: sid)
        }
    }

    /// 发送的唯一分流：内置命令 → 技能剥离 → 普通文本，之后才进 ChatSendPipeline。
    private func send(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // [S180] 纯音频/纯附件消息：正文为空但 pendingAttachments 有内容也允许走同一个发送入口。
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return false }
        if !trimmed.isEmpty, let cmd = ChatCommandParser.builtinCommand(matching: trimmed, in: slashCommands) {
            switch cmd.kind {
            case .action, .toggle, .thinkingPicker:
                ChatCommandActions.handle(cmd, session: session)
                revision += 1
                dismissKeyboard()
                return true
            case .disabled:
                dismissKeyboard()
                return true
            case .insertText, .skill:
                break
            }
        }
        let parsed = trimmed.isEmpty ? nil : ChatCommandParser.parseSkillCommand(trimmed)
        let text: String
        let skill: String?
        if let parsed {
            SkillManager.shared.incrementUseCount(parsed.skill)
            text = parsed.task.isEmpty
                ? String(format: String(localized: "please_complete_the_task_directly_using_the_skill"),
                         parsed.skill)
                : parsed.task
            skill = parsed.skill
        } else {
            text = trimmed
            skill = nil
        }
        let outcome = ChatSendPipeline.submit(ChatSendPipeline.Request(
            session: session, text: text,
            attachmentPaths: pendingAttachments.map(\.relativePath),
            skillName: skill, deepLinkCallback: nil))
        guard outcome.consumed else {
            // 前置校验失败：文字、附件、队列项都保持原样，只给一条提示。
            attachmentNotice = String(localized: "err_no_model_configured")
            return false
        }
        // [S142] 真正消费（发送/入队）成功：草稿即刻清空，不等输入清空后的防抖。
        PendingMessageStore.shared.clearDraft(for: session.id)
        if !outcome.droppedNames.isEmpty {
            attachmentNotice = String(format: String(localized: "attachments_modal_notice"),
                                      outcome.droppedNames.count)
        }
        pendingAttachments = []
        revision += 1
        dismissKeyboard()
        return true
    }

    // MARK: - [S166] 语音听写（开发选项开关，默认关闭）

    /// 长按输入框触发（ChatInputBar 的 LongPressGesture 已成功识别后才回调）。
    private func startVoiceDictation() {
        guard VoiceInputEntryPolicy.allowsLongPress(
            voiceInputEnabled: voiceInputEnabled,
            isInputExpanded: isInputBarExpanded,
            voiceIsActive: voiceInput.phase != .idle
        ) else { return }
        withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
            showAttachmentPanel = false
            isInputFocused = false
        }
        // 语音开始这一拍也主动 resign 一次，别等松手后 TextField 的迟到 tap 再弹键盘。
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let sendImmediately = voiceInputSendOnRelease
        // 录音前停掉正在播放的语音消息，避免麦克风录进扬声器声音。
        VoiceAudioMessagePlayer.shared.stop()
        if voiceInputSendAudio {
            let destination = makeVoiceAudioDestinationURL()
            voiceInput.beginRawAudio(destinationURL: destination) { url in
                handleRawAudioResult(url, sendImmediately: sendImmediately)
            }
        } else {
            voiceInput.begin { text in
                handleVoiceResult(text, sendImmediately: sendImmediately)
            }
        }
    }

    /// 抬手：只有「抬手直接发送」模式才结束识别；继续听模式要等面板上的「完成」。
    private func releaseVoicePress() {
        guard voiceInputEnabled, voiceInputSendOnRelease else { return }
        voiceInput.finish()
    }

    private func handleVoiceResult(_ raw: String, sendImmediately: Bool) {
        let spoken = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return }
        let merged = VoiceTranscriptComposer.append(spoken, to: inputText)
        inputText = merged
        if sendImmediately, send(merged) {
            inputText = ""
        }
        // sendImmediately 但 send 失败：inputText 保留，attachmentNotice 已由 send 给出原因。
    }

    /// [S180] 原生音频录音的唯一目标文件：录音结束就作为普通 InputAttachment 进入
    /// 既有 pendingAttachments/ChatSendPipeline（支持音频的模型自动走 input_audio，
    /// 不支持的模型由 AttachmentRules 走附件提示；不在 UI 层另开第二条发送通道）。
    private func makeVoiceAudioDestinationURL() -> URL {
        let directory = AttachmentRules.directory(for: session.id)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileName = String(localized: "voice_message") + ".wav"
        return directory.appendingPathComponent(AttachmentRules.storedName(for: fileName))
    }

    private func handleRawAudioResult(_ url: URL, sendImmediately: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let attachment = InputAttachment(
            id: UUID(),
            url: url,
            fileName: AttachmentRules.displayName(forStoredName: url.lastPathComponent),
            kind: .audio,
            isVoiceInput: true
        )
        pendingAttachments.append(attachment)
        if sendImmediately, send(inputText) {
            inputText = ""
        }
        // send 失败（例如未配模型）时附件和草稿都留着，用户可重试或删除。
    }

    /// [S143] 点添加密钥横幅：照旧打开服务商页并申请网络/本地网络权限（拒绝不闪退）。
    private func openProviderSettings() {
        showProviderSettings = true
        PermissionManager.shared.requestNetworkAccess()
        PermissionManager.shared.requestLocalNetwork()
    }

    // MARK: - [S154] 长按菜单动作（编辑 / 重试 / 折叠上方 / 从这里重跑）

    /// 回填该条用户消息到输入框并聚焦（不新建消息）。
    private func editMessage(_ messageID: UUID) {
        guard let msg = session.messages.first(where: { $0.id == messageID }),
              msg.role == .user else { return }
        inputText = msg.content
        isInputFocused = true
    }

    /// 重试 / 从这里重跑：ChatSendPipeline 截断到该轮 user 消息并复用原消息重新 startRun。
    private func retryMessage(_ messageID: UUID) {
        if ChatSendPipeline.retry(session: session, messageID: messageID) {
            revision += 1
        }
    }

    /// 折叠上方：给所选消息之前的历史生成摘要并设 compactAnchor；旧实现走同一
    /// generateCompactionSummary / buildHistory 机制，不新造上下文格式。
    private func bumpRevisionPreservingReading() {
        revision += 1
        preserveScrollRevision = revision
    }

    private func compactAbove(_ messageID: UUID) {
        guard AppState.shared?.chatRuntimes[session.id] == nil,
              let idx = session.messages.firstIndex(where: { $0.id == messageID }), idx > 0,
              preCompactingAnchorID == nil else { return }
        // [S232] 立刻在长按消息下方显示「预压缩上下文」虚线提示；摘要完成后再换成已压缩。
        preCompactingAnchorID = messageID
        bumpRevisionPreservingReading()
        Task { @MainActor in
            guard let summary = await AgentRunService.shared.generateCompactionSummary(
                session: session, anchorMessageID: messageID) else {
                preCompactingAnchorID = nil
                bumpRevisionPreservingReading()
                AppLogger.shared.warn("[CompactAbove] summary unavailable anchor=\(messageID.uuidString.prefix(8))",
                                      category: "Chat")
                return
            }
            guard session.messages.contains(where: { $0.id == messageID }) else {
                preCompactingAnchorID = nil
                bumpRevisionPreservingReading()
                return
            }
            let anchorChanged = session.compactAnchorID != messageID
            session.compactAnchorID = messageID
            session.compactSummary = summary
            preCompactingAnchorID = nil
            session.updatedAt = Date()
            SessionManager.shared.persist(session)
            // 换锚点时由 onChange 刷；同锚点重复压缩 onChange 不触发，这里显式刷。
            if !anchorChanged { bumpRevisionPreservingReading() }
            Task { await AgentRunService.shared.prepareContextOnSessionOpen(session, force: true) }
        }
    }

    // MARK: - 运行控制（S61 第一档7）：停止 / 软暂停 / 恢复

    private func pauseGeneration() { AgentRunService.shared.pauseGeneration(session: session) }
    private func resumeGeneration() { AgentRunService.shared.resumeGeneration(session: session) }
    private func stopGeneration() { _ = AgentRunService.shared.stopGeneration(session: session) }
}

// MARK: - [S122] 子代理浮层与详情页

extension ChatView {
    /// 子代理悬浮条：紫色首字母圆头像 + 名称，状态用 0.5pt 描边圈（与工具/思考指示器同语言）。
    /// 整条与排队消息行同高（36pt）；水平可滚；点开详情、长按二次确认关闭。
    private func subagentFloatingAvatars(_ subs: [SubagentCard]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(subs) { sub in
                    subagentCapsule(sub)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: ChatLayoutMetrics.queueRowHeight)
        .confirmationDialog(
            String(localized: "subagent_close_confirm_title"),
            isPresented: Binding(
                get: { pendingRemoveSubagent != nil },
                set: { if !$0 { pendingRemoveSubagent = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "subagent_close_button"), role: .destructive) {
                if let sub = pendingRemoveSubagent { closeSubagent(sub) }
                pendingRemoveSubagent = nil
            }
            Button(String(localized: "cancel"), role: .cancel) {
                pendingRemoveSubagent = nil
            }
        } message: {
            Text(String(localized: "subagent_close_confirm_message"))
        }
    }

    private func subagentCapsule(_ sub: SubagentCard) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Color(red: 0.38, green: 0.32, blue: 0.80))
                    .frame(width: 24, height: 24)
                Text(String(sub.name.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text(sub.name)
                .font(.system(size: 14))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(UIColor.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            if let ring = subagentCapsuleRing(sub.status) {
                // [S139] 对齐工具/思考指示器外框的统一 1pt 描边：0.5pt 落在 3x 屏是1.5px，
                // 圆角抗锯齿会显得断断续续（唐唐反馈子代理浮层外框有视觉问题）。
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(ring, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture {
            if let conv = subagentStore.conversation(for: session.id, subagentID: sub.id) {
                activeSubagentConversation = conv
            }
        }
        .onLongPressGesture { pendingRemoveSubagent = sub }
        .accessibilityLabel(Text(sub.name))
    }

    private func subagentCapsuleRing(_ status: SubagentStatus) -> Color? {
        switch status {
        case .completed: return .green
        case .error: return .red
        case .cancelled: return .gray
        case .running: return nil
        }
    }

    /// 与智能体侧 close_subagent 同一 SubagentLifecycle.close 路径（取消运行 → 清 Registry → 移除卡片/对话）。
    private func closeSubagent(_ sub: SubagentCard) {
        _ = SubagentLifecycle.close(
            sessionID: session.id,
            subagentID: sub.id,
            cancel: { [weak appState] id in
                appState?.chatRuntimes[session.id]?.cancelSubagent(subagentID: id)
            }
        )
        if activeSubagentConversation?.id == sub.id { activeSubagentConversation = nil }
    }
}

/// [S122] 子代理对话的只读渲染模型：把 SubagentConversation（任务/回复/工具/思考/流式）
/// 映射成 ChatSession，复用的正是主会话的 RowProjection→HeightAuthority→ChatListController 新渲染栈。
/// 不接输入、不接主会话 runtime 流（bindStream=false）。
@MainActor
private final class SubagentDetailModel: ObservableObject {
    let conversation: SubagentConversation
    let session: ChatSession
    @Published private(set) var revision = 0
    /// SubagentStore 的流式提交是直接改 SubagentMsg 的 @Published 字段，不会发
    /// conversation.objectWillChange（messages 数组本身没换）。必须逐个消息订阅，否则详情不刷新。
    private var messageObservers: [ObjectIdentifier: AnyCancellable] = [:]

    init(conversation: SubagentConversation, sessionID: UUID) {
        self.conversation = conversation
        self.session = ChatSession(id: sessionID, title: conversation.name)
        sync()
    }

    func sync() {
        session.title = conversation.name
        session.messages = conversation.messages.map { m in
            let role: MessageRole = (m.role == .task) ? .user : .assistant
            let c = ChatMessage(id: m.id, role: role, content: m.text, isStreaming: m.isStreaming)
            if m.role == .response {
                c.toolCalls = m.toolCalls
                c.reasoningSegments = m.reasoningSegments
                c.wasInterrupted = m.wasInterrupted
            }
            return c
        }
        for m in conversation.messages {
            let key = ObjectIdentifier(m)
            if messageObservers[key] == nil {
                messageObservers[key] = m.objectWillChange
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in self?.sync() }
            }
        }
        revision &+= 1
    }
}

/// 「智能体 ↔ 子代理」对话详情页：底部 sheet，无输入框（子代理只接主智能体任务）。
/// 任务按用户气泡、回复按助手正文（含思考/工具指示器）渲染；流式时随 conversation 更新。
struct SubagentChatView: View {
    @ObservedObject var conversation: SubagentConversation
    let sessionID: UUID
    @StateObject private var model: SubagentDetailModel
    @StateObject private var viewport = ChatViewportMetrics()
    @Environment(\.dismiss) private var dismiss

    init(conversation: SubagentConversation, sessionID: UUID) {
        self.conversation = conversation
        self.sessionID = sessionID
        _model = StateObject(wrappedValue: SubagentDetailModel(conversation: conversation, sessionID: sessionID))
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Divider()
                if conversation.messages.isEmpty {
                    Spacer()
                    ProgressView(String(localized: "preparing_subagent"))
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    // 复用主会话同一套新列表渲染（RowProjection/HeightAuthority/ChatListController）。
                    // bindStream=false：不被父会话 runtime 的 token 驱动；conversation 自己驱动 revision。
                    ChatListRepresentable(session: model.session, revision: model.revision,
                                          bandHeight: 0, viewport: viewport,
                                          experimentalInput: false,
                                          scrollToMessageID: nil, searchQuery: nil,
                                          onScrollTargetConsumed: {},
                                          preserveScrollOnRevision: true, bindStream: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // @Published 的 objectWillChange 在赋值前发出，延后一拍再同步，拿到的才是新文本/消息。
        .onReceive(conversation.objectWillChange) { _ in
            DispatchQueue.main.async { model.sync() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill((conversation.status == .error) ? Color.red.opacity(0.15) : Color.accentColor.opacity(0.15))
                    .frame(width: 36, height: 36)
                Image(systemName: statusIcon(conversation.status))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor(conversation.status))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.name)
                    .font(.headline)
                    .fontWeight(.semibold)
                HStack(spacing: 4) {
                    Text(statusText(conversation.status))
                        .font(.caption)
                        .foregroundStyle(statusColor(conversation.status))
                    if !conversation.modelDisplay.isEmpty {
                        Text("\(conversation.modelDisplay) · \(conversation.thinkingDisplay)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button(String(localized: "done")) { dismiss() }
                .font(.callout)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func statusText(_ s: SubagentStatus) -> String {
        switch s {
        case .running: return String(localized: "processing_status")
        case .error: return String(localized: "error_title")
        case .completed: return String(localized: "completed")
        case .cancelled: return String(localized: "cancelled")
        }
    }

    private func statusIcon(_ s: SubagentStatus) -> String {
        switch s {
        case .running: return "cpu"
        case .error: return "exclamationmark.triangle"
        case .completed: return "checkmark.circle.fill"
        case .cancelled: return "xmark.circle.fill"
        }
    }

    private func statusColor(_ s: SubagentStatus) -> Color {
        switch s {
        case .running: return .accentColor
        case .error: return .red
        case .completed: return .green
        case .cancelled: return .secondary
        }
    }
}

/// SwiftUI 只做宿主，列表与滚动全部由 UIKit 侧按单一权威消费 RowTable。
private struct ChatListRepresentable: UIViewControllerRepresentable {
    let session: ChatSession
    let revision: Int
    /// [S232] 摘要生成中的预压缩锚点；nil 时列表不显示预压缩行。
    var preCompactingAnchorID: UUID? = nil
    let bandHeight: CGFloat
    let viewport: ChatViewportMetrics
    /// [S105] 实验输入下 contentInsetAdjustmentBehavior 改 .never，避免 SwiftUI
    /// 键盘 safe area 34→0 时 UIScrollView 自动拨 offset 34（面板→键盘“弹一下”）。
    let experimentalInput: Bool
    /// [S122] 首页搜索命中的消息 ID：首帧建表后滚到该消息；nil = 普通从底部进入。
    let scrollToMessageID: UUID?
    /// [S124] 首页搜索词：在目标消息的若干行里优先选「正文包含搜索词」的那一行。
    let searchQuery: String?
    /// 定位完成或目标不存在时回调（ChatView 清 AppState.scrollToMessageID，防复滚）。
    let onScrollTargetConsumed: () -> Void
    /// [S154] 长按菜单动作。子代理详情不传（无 edit/retry/compact 处理器，菜单自动隐藏）。
    var onEditMessage: ((UUID) -> Void)? = nil
    var onRetryMessage: ((UUID) -> Void)? = nil
    var onCompactAbove: ((UUID) -> Void)? = nil
    var onRerunFromHere: ((UUID) -> Void)? = nil
    /// [S122] 被动 revision（子代理详情每批流式）用：贴底才跟随，上滑阅读时保锚点。
    var preserveScrollOnRevision: Bool = false
    /// [S122] 子代理详情关掉主会话 runtime 的流式订阅，避免父会话 token 驱动子代理列表。
    var bindStream: Bool = true

    final class Coordinator {
        var onScrollTargetConsumed: (() -> Void)?
        var onEditMessage: ((UUID) -> Void)?
        var onRetryMessage: ((UUID) -> Void)?
        var onCompactAbove: ((UUID) -> Void)?
        var onRerunFromHere: ((UUID) -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> ChatListController {
        let controller = ChatListController(session: session, style: .current(),
                                            experimentalInput: experimentalInput,
                                            bindStream: bindStream)
        controller.preCompactingAnchorID = preCompactingAnchorID
        controller.lastRevision = revision
        controller.attach(viewport)
        context.coordinator.onScrollTargetConsumed = onScrollTargetConsumed
        controller.onScrollTargetConsumed = { [weak coordinator = context.coordinator] in
            coordinator?.onScrollTargetConsumed?()
        }
        context.coordinator.onEditMessage = onEditMessage
        context.coordinator.onRetryMessage = onRetryMessage
        context.coordinator.onCompactAbove = onCompactAbove
        context.coordinator.onRerunFromHere = onRerunFromHere
        controller.onEditMessage = { [weak coordinator = context.coordinator] id in coordinator?.onEditMessage?(id) }
        controller.onRetryMessage = { [weak coordinator = context.coordinator] id in coordinator?.onRetryMessage?(id) }
        controller.onCompactAbove = { [weak coordinator = context.coordinator] id in coordinator?.onCompactAbove?(id) }
        controller.onRerunFromHere = { [weak coordinator = context.coordinator] id in coordinator?.onRerunFromHere?(id) }
        controller.setScrollTarget(scrollToMessageID, searchQuery: searchQuery)
        return controller
    }

    func updateUIViewController(_ controller: ChatListController, context: Context) {
        controller.preCompactingAnchorID = preCompactingAnchorID
        controller.setExperimentalInput(experimentalInput)
        controller.setViewportInsets(bandHeight: bandHeight)
        context.coordinator.onScrollTargetConsumed = onScrollTargetConsumed
        context.coordinator.onEditMessage = onEditMessage
        context.coordinator.onRetryMessage = onRetryMessage
        context.coordinator.onCompactAbove = onCompactAbove
        context.coordinator.onRerunFromHere = onRerunFromHere
        controller.onScrollTargetConsumed = { [weak coordinator = context.coordinator] in
            coordinator?.onScrollTargetConsumed?()
        }
        controller.onEditMessage = { [weak coordinator = context.coordinator] id in coordinator?.onEditMessage?(id) }
        controller.onRetryMessage = { [weak coordinator = context.coordinator] id in coordinator?.onRetryMessage?(id) }
        controller.onCompactAbove = { [weak coordinator = context.coordinator] id in coordinator?.onCompactAbove?(id) }
        controller.onRerunFromHere = { [weak coordinator = context.coordinator] id in coordinator?.onRerunFromHere?(id) }
        controller.setScrollTarget(scrollToMessageID, searchQuery: searchQuery)
        guard revision != controller.lastRevision else { return }
        controller.lastRevision = revision
        if preserveScrollOnRevision {
            controller.refreshPreservingReading()
        } else {
            controller.refresh(intent: .pinBottom)
        }
    }
}


/// [S103] 只有实验输入形态（双行输入 + 键盘等高附件面板）才忽略系统 keyboard safe area，
/// 由手动的 bottomReserveHeight 顶起输入栏。默认旧形态（单行 + 外置 + 菜单）继续使用
/// 系统 keyboard safe area（S93 的已验证行为），不能整体忽略。
private struct IgnoreKeyboardSafeAreaForAttachmentPanel: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.ignoresSafeArea(.keyboard, edges: .bottom)
        } else {
            content
        }
    }
}


/// [S143] 「添加密钥」引导条：复用排队行的固定行高 + 磨砂底 + 12pt 圆角，橙色虚线边（旧版样式）。
/// 未配置任意服务商密钥时在输入栏上方出现；点击由 ChatView 打开 ProviderSettingsView。
private struct ChatProviderKeyBanner: View {
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .font(.system(size: 15))
                .foregroundStyle(.orange)
            Text(String(localized: "add_api_key"))
                .font(.system(size: 14))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: ChatLayoutMetrics.queueRowHeight)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.orange.opacity(0.5),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture(perform: onTap)
    }
}


// MARK: - [S221] 会话标题缩放转场（开发者实验）

/// 源胶囊种类：会话标题 → 灵魂设置；模型名 → 模型管理；首页齿轮 → 设置；首页标题 → 灵魂。
enum HeaderZoomTarget: Hashable { case soul, model, settings }

/// [S223] 开发者实验：同一转场的时间倍率（1.0x = 当前基准，越大越慢）。
/// 只作用于缩放转场的 duration；不改源 frame / spring 阻尼 / fullScreenCover 旧路径。
enum HeaderZoomTiming {
    static let transitionEnabledKey = "dev.headerZoomTransition"
    /// [S226] 唐唐：用户不需要解锁隐藏的开发者选项也能直接体验 → 总开关默认开。
    /// 已打开过开发者选项的用户仍可在开关里明确关闭（用户已保存的 false 保持不变）。
    static let defaultTransitionEnabled = true
    static let durationScaleKey = "dev.headerZoomDurationScale"
    /// [S225] 唐唐测完定稿：默认 1.25x（1.0x 仍是原始时长基准）。
    static let defaultScale: Double = 1.25
    /// [S224] 唐唐指定档位：0.5x 更快，1.0x 基准，1.5x/1.75x 更慢。
    static let presets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75]

    static func label(for scale: Double) -> String {
        let text = String(format: "%g", scale)
        return (text.contains(".") ? text : text + ".0") + "x"
    }

    static var currentScale: Double {
        let value = UserDefaults.standard.double(forKey: durationScaleKey)
        // [S224] 旧实验版存过 2.0/3.0 等现已不在预设里的值 → 回基准 1.0；
        // 避免 Picker 选不中、动画继续跑一个用户设置页看不到的倍率。
        guard value.isFinite, presets.contains(value) else { return defaultScale }
        return value
    }

    static func duration(isPresenting: Bool, scale: Double = currentScale) -> TimeInterval {
        let safeScale = min(max(scale.isFinite ? scale : defaultScale, 0.5), 5.0)
        return (isPresenting ? 0.48 : 0.38) * safeScale
    }
}

/// 全屏 UIKit 转场：把目标页从源胶囊 frame 以非线性 spring 放大，dismiss 时原路缩回。
/// 用 UIKit 而非 fullScreenCover：后者的系统滑入动画不可替换，也盖不到导航栏。
@MainActor
final class HeaderZoomTransitionCoordinator: NSObject, UIViewControllerTransitioningDelegate {
    static let shared = HeaderZoomTransitionCoordinator()
    private var sourceFrame: CGRect = .zero
    private var presented: UIViewController?

    func present(_ content: AnyView, sourceFrame: CGRect) {
        if let presented, presented.presentingViewController != nil { return }
        guard let host = FilePreviewPresenter.topViewController() else { return }
        self.sourceFrame = sourceFrame
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = .clear
        controller.modalPresentationStyle = .custom
        controller.transitioningDelegate = self
        presented = controller
        host.present(controller, animated: true)
    }

    func dismiss() {
        guard let presented else { return }
        AppLogger.shared.info("[HeaderZoom] dismiss", category: "Chat", subsystem: "Zoom")
        presented.dismiss(animated: true) { [weak self] in self?.presented = nil }
    }

    func presentationController(forPresented presented: UIViewController,
                                presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        HeaderZoomPresentationController(presentedViewController: presented, presenting: presenting)
    }

    func animationController(forPresented presented: UIViewController,
                             presenting: UIViewController?,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        HeaderZoomAnimator(sourceFrame: sourceFrame, isPresenting: true,
                           durationScale: HeaderZoomTiming.currentScale)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        // SettingsView 自己用 @Environment(\.dismiss) 关闭（不经过 coordinator.dismiss()）；
        // 在转场委托里清掉强引用，避免已关闭的 hosting controller 一直留着。
        presented = nil
        return HeaderZoomAnimator(sourceFrame: sourceFrame, isPresenting: false,
                                  durationScale: HeaderZoomTiming.currentScale)
    }
}

private final class HeaderZoomPresentationController: UIPresentationController {
    override var frameOfPresentedViewInContainerView: CGRect {
        containerView?.bounds ?? .zero
    }

    override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        presentedView?.frame = frameOfPresentedViewInContainerView
    }
}

/// 源 frame → 全屏 frame 的 spring 插值。present 与 dismiss 用同一份 sourceFrame，
/// 保证关闭时缩回原胶囊而不只是消失；Reduce Motion 时退化为简单淡入淡出。
private final class HeaderZoomAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let sourceFrame: CGRect
    private let isPresenting: Bool
    private let durationScale: Double

    init(sourceFrame: CGRect, isPresenting: Bool, durationScale: Double = HeaderZoomTiming.defaultScale) {
        self.sourceFrame = sourceFrame
        self.isPresenting = isPresenting
        self.durationScale = durationScale
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        HeaderZoomTiming.duration(isPresenting: isPresenting, scale: durationScale)
    }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let container = context.containerView as UIView? else { return }
        let containerBounds = container.bounds
        let source = container.convert(sourceFrame, from: nil)
        let reducedMotion = UIAccessibility.isReduceMotionEnabled

        // 源胶囊相对全屏的缩放（宽高分别取比值，Pill 的 capsule 形状会自然铺满成全屏）。
        let sourceWidth = max(1, min(source.width, containerBounds.width))
        let sourceHeight = max(1, min(source.height, containerBounds.height))
        let sx = max(0.015, sourceWidth / max(1, containerBounds.width))
        let sy = max(0.015, sourceHeight / max(1, containerBounds.height))
        let sourceCenter = CGPoint(x: source.midX, y: source.midY)
        let screenCenter = CGPoint(x: containerBounds.midX, y: containerBounds.midY)

        if isPresenting {
            guard let toView = context.viewController(forKey: .to)?.view else {
                context.completeTransition(false)
                return
            }
            container.addSubview(toView)
            toView.frame = containerBounds
            toView.layoutIfNeeded()
            toView.clipsToBounds = true
            if reducedMotion {
                toView.alpha = 0
                UIView.animate(withDuration: 0.2, animations: { toView.alpha = 1 }) { finished in
                    toView.layer.cornerRadius = 0
                    context.completeTransition(!context.transitionWasCancelled)
                }
                return
            }
            toView.transform = CGAffineTransform(scaleX: sx, y: sy)
            toView.center = sourceCenter
            toView.layer.cornerRadius = max(1, sourceHeight / 2 / sy)
            UIView.animate(withDuration: transitionDuration(using: context), delay: 0,
                           usingSpringWithDamping: 0.82, initialSpringVelocity: 0.25,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                toView.transform = .identity
                toView.center = screenCenter
                toView.layer.cornerRadius = 0
            } completion: { _ in
                toView.transform = .identity
                toView.center = screenCenter
                toView.layer.cornerRadius = 0
                context.completeTransition(!context.transitionWasCancelled)
            }
        } else {
            guard let fromView = context.viewController(forKey: .from)?.view else {
                context.completeTransition(false)
                return
            }
            fromView.clipsToBounds = true
            if reducedMotion {
                UIView.animate(withDuration: 0.2, animations: { fromView.alpha = 0 }) { _ in
                    context.completeTransition(!context.transitionWasCancelled)
                }
                return
            }
            UIView.animate(withDuration: transitionDuration(using: context), delay: 0,
                           usingSpringWithDamping: 0.9, initialSpringVelocity: 0.2,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                fromView.transform = CGAffineTransform(scaleX: sx, y: sy)
                fromView.center = sourceCenter
                fromView.layer.cornerRadius = max(1, sourceHeight / 2 / sy)
                fromView.alpha = 0.15
            } completion: { _ in
                fromView.transform = .identity
                fromView.center = screenCenter
                fromView.layer.cornerRadius = 0
                fromView.alpha = 1
                context.completeTransition(!context.transitionWasCancelled)
            }
        }
    }
}
