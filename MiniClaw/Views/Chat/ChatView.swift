import SwiftUI

struct ChatView: View {
    let session: ChatSession

    @State private var inputText = ""
    /// 每次发送 +1，驱动列表重建（不做隐式观察，数据流单向）。
    @State private var revision = 0
    @State private var showTokenUsage = false
    @State private var showTerminal = false
    @State private var showBrowser = false

    var body: some View {
        ChatListRepresentable(session: session, revision: revision)
            .overlay(alignment: .bottom) {
                ChatInputBar(text: $inputText) { text in
                    ChatSendPipeline.submit(ChatSendPipeline.Request(
                        session: session,
                        text: text,
                        attachmentPaths: [],
                        skillName: nil,
                        deepLinkCallback: nil
                    ))
                    revision += 1
                }
                .padding(.horizontal, ChatLayoutMetrics.horizontalInset)
                .padding(.bottom, 8)
            }
            .navigationTitle(session.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { sessionMenu }
            }
            .sheet(isPresented: $showTokenUsage) { SessionTokenUsageView(session: session) }
            .sheet(isPresented: $showBrowser) {
                BrowserView(startURL: nil).presentationDetents([.large])
            }
            .fullScreenCover(isPresented: $showTerminal) {
                TerminalView(initialSessionID: session.id, initialSessionTitle: session.title)
            }
            .onAppear { BrowserEngineAdapter.shared.setSession(session.id) }
            .onReceive(NotificationCenter.default.publisher(for: .chatInputAppendRequested)) { note in
                guard let text = note.userInfo?["text"] as? String else { return }
                inputText += text
            }
    }

    /// 右上角菜单：只接现成页面，不放假按钮。
    private var sessionMenu: some View {
        Menu {
            Button { showTokenUsage = true } label: {
                Label(String(localized: "context_usage"), systemImage: "gauge.with.needle")
            }
            Divider()
            Button { showTerminal = true } label: {
                Label(String(localized: "terminal"), systemImage: "terminal")
            }
            Button { showBrowser = true } label: {
                Label(String(localized: "browser"), systemImage: "safari")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .transaction { $0.animation = nil }
    }
}

/// SwiftUI 只做宿主，列表与滚动全部由 UIKit 侧按单一权威消费 RowTable。
private struct ChatListRepresentable: UIViewControllerRepresentable {
    let session: ChatSession
    let revision: Int

    func makeUIViewController(context: Context) -> ChatListController {
        let controller = ChatListController(session: session, style: .current())
        controller.lastRevision = revision
        return controller
    }

    func updateUIViewController(_ controller: ChatListController, context: Context) {
        guard revision != controller.lastRevision else { return }
        controller.lastRevision = revision
        controller.refresh(intent: .pinBottom)
    }
}
