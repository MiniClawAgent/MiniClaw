import SwiftUI
import UIKit

/// [MCL] M4 feedback: remote conversation presented as a real NavigationStack
/// push (right-to-left, system back/swipe). It reuses the local chat page's
/// primitives: ChatListRepresentable/ChatListController, ChatHeaderBackdrop,
/// AppHeaderTitlePills, ChatInputBar, SlashCommandOverlay and the attachment
/// panel/picker. Local-only features (runtime, queue, subagent, TTS, local
/// drafts/settings) stay out of the remote page.
struct MCLRemoteConversationView: View {
    @StateObject private var model: MCLRemoteConversationModel
    @StateObject private var viewport = ChatViewportMetrics()
    @StateObject private var voiceInput = VoiceDictationController()
    @ObservedObject private var connection = MCLConnectionController.shared
    @AppStorage("dev.attachmentPanelInput") private var usesAttachmentPanelInput = false

    @State private var inputText = ""
    @State private var pendingAttachments: [InputAttachment] = []
    @State private var attachmentSource: ChatAttachmentSource?
    @State private var attachmentNotice: String?
    @State private var showAttachmentPanel = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var lastKeyboardHeight: CGFloat = 0
    @State private var keyboardAnimationDuration: Double = 0.25
    @FocusState private var isInputFocused: Bool

    init(hostID: String, summary: MCLSessionSummary) {
        _model = StateObject(wrappedValue: MCLRemoteSessionStore.shared.model(hostID: hostID, summary: summary))
    }

    var body: some View {
        ZStack {
            ThemeBackground(slot: .chat)
            ChatListRepresentable(
                session: model.chatSession,
                revision: model.revision,
                bandHeight: bandHeight,
                viewport: viewport,
                experimentalInput: usesAttachmentPanelInput,
                scrollToMessageID: nil,
                searchQuery: nil,
                onScrollTargetConsumed: {},
                preserveScrollOnRevision: true,
                bindStream: false
            )
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
            .id(model.chatSession.id)

            if model.chatSession.messages.isEmpty {
                emptyState
            }
            ChatHeaderBackdrop(tint: Color(uiColor: ChatLayoutMetrics.accentColor))
        }
        .overlay(alignment: .top) {
            remoteTopOverlays
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
                if let attachmentNotice {
                    ChatAttachmentNotice(text: attachmentNotice) { self.attachmentNotice = nil }
                }
                ChatInputBar(
                    text: $inputText,
                    attachments: $pendingAttachments,
                    focus: $isInputFocused,
                    onDismissKeyboard: dismissKeyboard,
                    commands: remoteSlashCommands,
                    onSlashCommand: handleSlashCommand,
                    usesExperimentalInput: usesAttachmentPanelInput,
                    onPickAttachments: { attachmentSource = $0 },
                    isExpanded: isInputBarExpanded,
                    isAttachmentPanelShown: isAttachmentControlActive,
                    onToggleAttachmentPanel: toggleAttachmentPanel,
                    onSend: submitRemote,
                    runtime: nil,
                    onPause: { Task { await model.stop() } },
                    onResume: {},
                    onStop: { Task { await model.stop() } },
                    viewport: viewport,
                    voiceInput: voiceInput,
                    voiceInputEnabled: false,
                    onVoicePress: {},
                    onVoiceRelease: {},
                    onVoiceFinish: {},
                    onVoiceCancel: {},
                    runPhase: inputRunPhase
                )
                .overlay(alignment: .bottom) {
                    if !isInputBarExpanded {
                        Text(String(localized: "ai_generated_disclaimer"))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .offset(y: 21)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, ChatLayoutMetrics.horizontalInset)
            .padding(.bottom, 8 + bottomReserveHeight)
        }
        .overlay(alignment: .bottom) {
            if usesAttachmentPanelInput && showAttachmentPanel {
                ChatAttachmentPanel(
                    selectedPhotoAssetIDs: Set(pendingAttachments.compactMap(\.sourcePhotoAssetID)),
                    onSelectSource: selectAttachmentSource,
                    onPickURLs: addSelectedPhotoURLs,
                    onDeselectAsset: deselectPhotoAsset
                )
                .frame(height: attachmentPanelTotalHeight)
                .offset(y: windowBottomSafeArea)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .modifier(IgnoreKeyboardSafeAreaForAttachmentPanel(enabled: usesAttachmentPanelInput))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                AppHeaderTitlePills(
                    title: model.summary.title,
                    model: statusText,
                    onTitleTap: {},
                    onModelTap: {},
                    isInteractive: false
                )
            }
            ToolbarItem(placement: .navigationBarTrailing) { remoteMenu }
        }
        .fullScreenCover(item: $attachmentSource, onDismiss: {
            if usesAttachmentPanelInput { isInputFocused = true }
        }) { source in
            ChatAttachmentPicker(source: source) { urls in
                guard !urls.isEmpty else { return }
                pendingAttachments.append(contentsOf:
                    ChatAttachmentStore.importFiles(urls, sessionID: model.chatSession.id))
                attachmentNotice = String(localized: "mcl_remote_attachments_unavailable")
            }
        }
        .task { await model.start() }
        .onChange(of: connection.phase) { phase in
            if phase == .connected {
                Task { await model.connectionBecameConnected() }
            } else {
                model.connectionBecameDisconnected()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
            guard usesAttachmentPanelInput, isInputFocused, attachmentSource == nil,
                  !showAttachmentPanel else { return }
            let height = UIScreen.main.bounds.height - value.cgRectValue.minY
            if height > 80 && height <= 480 {
                let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                let effectiveDuration = max(0.18, duration * 0.65)
                keyboardAnimationDuration = effectiveDuration
                lastKeyboardHeight = height
                if abs(height - keyboardHeight) > 0.5 {
                    withAnimation(.easeOut(duration: effectiveDuration)) { keyboardHeight = height }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            guard usesAttachmentPanelInput else { return }
            if keyboardHeight != 0 {
                withAnimation(.easeOut(duration: keyboardAnimationDuration)) { keyboardHeight = 0 }
            }
            if isInputFocused && !showAttachmentPanel { isInputFocused = false }
        }
        .onChange(of: bottomReserveHeight) { _ in
            guard usesAttachmentPanelInput else { return }
            DispatchQueue.main.async { viewport.renotifyAfterLayout() }
            viewport.followLayoutAnimation(duration: keyboardAnimationDuration)
        }
    }

    // MARK: - Header and top overlays

    private var statusText: String {
        if model.pendingApproval { return String(localized: "mcl_remote_waiting_computer") }
        if model.isRunning { return String(localized: "mcl_remote_status_running") }
        return String(localized: "mcl_remote_status_idle")
    }

    private var inputRunPhase: ChatInputRunPhase {
        (model.isRunning || model.isSending) ? .responding : .idle
    }

    private var remoteMenu: some View {
        Menu {
            if model.isRunning {
                Button(role: .destructive) {
                    Task { await model.stop() }
                } label: {
                    Label(String(localized: "stop_generation"), systemImage: "stop.circle")
                }
                Divider()
            }
            Button {
                Task { await model.retry() }
            } label: {
                Label(String(localized: "mcl_remote_retry"), systemImage: "arrow.clockwise")
            }
            if model.hasMore {
                Button {
                    Task { await model.loadOlder() }
                } label: {
                    Label(String(localized: "mcl_remote_load_older"), systemImage: "arrow.up")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var remoteTopOverlays: some View {
        VStack(spacing: 8) {
            if let error = model.errorText {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button(String(localized: "mcl_remote_retry")) {
                        Task { await model.retry() }
                    }
                    .font(.footnote.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 12)
            }
            if model.hasMore || model.isLoadingOlder {
                Button {
                    guard !model.isLoadingOlder else { return }
                    Task { await model.loadOlder() }
                } label: {
                    HStack(spacing: 6) {
                        if model.isLoadingOlder {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(String(localized: "mcl_remote_load_older"))
                            .font(.footnote)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.isLoadingOlder)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text(String(localized: "loading"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .allowsHitTesting(false)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text(String(localized: "mcl_remote_empty_history"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Remote slash commands

    private var remoteSlashCommands: [SlashCommandItem] {
        [
            SlashCommandItem(
                id: "remote-stop", icon: "stop.circle", title: "/stop",
                subtitle: String(localized: "mcl_remote_command_stop_subtitle"), kind: .action
            ),
            SlashCommandItem(
                id: "remote-refresh", icon: "arrow.clockwise", title: "/refresh",
                subtitle: String(localized: "mcl_remote_command_refresh_subtitle"), kind: .action
            ),
            SlashCommandItem(
                id: "remote-older", icon: "arrow.up", title: "/loadolder",
                subtitle: String(localized: "mcl_remote_command_older_subtitle"), kind: .action
            ),
        ]
    }

    private func handleSlashCommand(_ cmd: SlashCommandItem) {
        if let index = inputText.lastIndex(of: "/"),
           !inputText[inputText.index(after: index)...].contains(" ") {
            inputText = String(inputText[..<index])
        }
        switch cmd.id {
        case "remote-stop":
            Task { await model.stop() }
        case "remote-refresh":
            Task { await model.retry() }
        case "remote-older":
            Task { await model.loadOlder() }
        default:
            break
        }
    }

    // MARK: - Sending

    private func submitRemote(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let command = remoteSlashCommands.first(where: { $0.title == trimmed }) {
            handleSlashCommand(command)
            return true
        }
        guard pendingAttachments.isEmpty else {
            attachmentNotice = String(localized: "mcl_remote_attachments_unavailable")
            return false
        }
        // Optimistically clear through ChatInputBar's Bool contract, then restore
        // the draft if the Host rejects the prompt.
        Task { @MainActor in
            let accepted = await model.send(raw)
            if accepted {
                inputText = ""
                attachmentNotice = nil
                dismissKeyboard()
            } else if inputText.isEmpty {
                inputText = raw
            }
        }
        return true
    }

    // MARK: - Composer geometry (same rules as ChatView)

    private var bandHeight: CGFloat {
        let accessoryCount = attachmentNotice == nil ? 0 : 1
        return CGFloat(accessoryCount)
            * (ChatLayoutMetrics.queueRowHeight + ChatLayoutMetrics.queueRowSpacing)
    }

    private var isInputBarExpanded: Bool {
        guard usesAttachmentPanelInput else { return isInputFocused }
        return isInputFocused || showAttachmentPanel || keyboardHeight > 0
    }

    private var isAttachmentControlActive: Bool { showAttachmentPanel }

    private var bottomReserveHeight: CGFloat {
        guard usesAttachmentPanelInput else { return 0 }
        if showAttachmentPanel { return max(0, lastKeyboardHeight - windowBottomSafeArea) }
        if keyboardHeight > 0 { return max(0, keyboardHeight - windowBottomSafeArea) }
        return 0
    }

    private var attachmentPanelTotalHeight: CGFloat {
        max(200, lastKeyboardHeight > 80 ? lastKeyboardHeight : (340 + windowBottomSafeArea))
    }

    private var windowBottomSafeArea: CGFloat {
        let raw = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .safeAreaInsets.bottom ?? 0
        return (raw >= 0 && raw <= 80) ? raw : 34
    }

    private func toggleAttachmentPanel() {
        if showAttachmentPanel {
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

    private func selectAttachmentSource(_ source: ChatAttachmentSource) {
        showAttachmentPanel = false
        attachmentSource = source
    }

    private func addSelectedPhotoURLs(_ assetID: String, _ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var imported = ChatAttachmentStore.importFiles(urls, sessionID: model.chatSession.id)
        for i in imported.indices { imported[i].sourcePhotoAssetID = assetID }
        pendingAttachments.append(contentsOf: imported)
        attachmentNotice = String(localized: "mcl_remote_attachments_unavailable")
    }

    private func deselectPhotoAsset(_ assetID: String) {
        let matched = pendingAttachments.filter { $0.sourcePhotoAssetID == assetID }
        for item in matched { ChatAttachmentStore.remove(item) }
        pendingAttachments.removeAll { $0.sourcePhotoAssetID == assetID }
    }

    private func dismissKeyboard() {
        if isInputFocused || showAttachmentPanel {
            withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
                showAttachmentPanel = false
                isInputFocused = false
            }
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
