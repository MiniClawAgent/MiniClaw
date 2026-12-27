import SwiftUI
import UIKit

/// [MCL] M4 远程会话页：历史分页、发送、实时流式内容、停止当前回合。
/// 消息渲染复用本机的 RowProjection → HeightAuthority → ChatListController → ChatRowCell，
/// 但数据来自 DSH Host 会话桥，不写入本机会话库。
struct MCLRemoteConversationView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: MCLRemoteConversationModel
    @StateObject private var viewport = ChatViewportMetrics()
    @ObservedObject private var connection = MCLConnectionController.shared
    @State private var input = ""
    @FocusState private var inputFocused: Bool

    init(hostID: String, summary: MCLSessionSummary) {
        _model = StateObject(wrappedValue: MCLRemoteConversationModel(hostID: hostID, summary: summary))
    }

    var body: some View {
        ZStack {
            ThemeBackground(slot: .chat).ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if let error = model.errorText {
                    errorBanner(error)
                }
                if model.hasMore || model.isLoadingOlder {
                    loadOlderBar
                }
                chatContent
                inputBar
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
        .onDisappear { model.leave() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(String(localized: "done")) { dismiss() }
                .fontWeight(.medium)
            Spacer(minLength: 8)
            VStack(spacing: 2) {
                Text(model.summary.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(model.pendingApproval ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            // 与左侧“完成”等宽，保持标题真正居中；不额外加没有被要求的按钮。
            Text(String(localized: "done"))
                .fontWeight(.medium)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var statusText: String {
        if model.pendingApproval { return String(localized: "mcl_remote_waiting_computer") }
        if model.isRunning { return String(localized: "mcl_remote_status_running") }
        return String(localized: "mcl_remote_status_idle")
    }

    private func errorBanner(_ error: String) -> some View {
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
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    private var loadOlderBar: some View {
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
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !model.isLoadingOlder else { return }
            Task { await model.loadOlder() }
        }
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var chatContent: some View {
        if model.isLoading && model.chatSession.messages.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                ProgressView()
                Text(String(localized: "loading"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.chatSession.messages.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text(String(localized: "mcl_remote_empty_history"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            MCLRemoteChatListRepresentable(
                session: model.chatSession,
                revision: model.revision,
                viewport: viewport
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(String(localized: "mcl_remote_input_placeholder"), text: $input, axis: .vertical)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .disabled(model.isSending)
                .onSubmit {
                    submit()
                }

            if model.isRunning {
                Button {
                    Task { await model.stop() }
                } label: {
                    if model.isStopping {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .bold))
                    }
                }
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.red.opacity(0.14)))
                .foregroundStyle(.red)
                .disabled(model.isStopping)
                .accessibilityLabel(Text(String(localized: "stop_generation")))
            }

            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
            }
            .disabled(!model.canSend || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(Text(String(localized: "send")))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func submit() {
        let text = input
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await model.send(text) {
                input = ""
                inputFocused = true
            }
        }
    }
}

/// [MCL] M4 远程会话列表宿主：复用 ChatListController（RowProjection → HeightAuthority →
/// ChatRowCell），关闭主会话 runtime 流绑定，只由远程模型 revision 驱动重建。
private struct MCLRemoteChatListRepresentable: UIViewControllerRepresentable {
    let session: ChatSession
    let revision: Int
    let viewport: ChatViewportMetrics

    func makeUIViewController(context: Context) -> ChatListController {
        let controller = ChatListController(
            session: session, style: .current(),
            experimentalInput: false, bindStream: false
        )
        controller.lastRevision = revision
        controller.attach(viewport)
        return controller
    }

    func updateUIViewController(_ controller: ChatListController, context: Context) {
        guard revision != controller.lastRevision else { return }
        controller.lastRevision = revision
        controller.refreshPreservingReading()
    }
}
