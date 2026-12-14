import SwiftUI

struct ChatView: View {
    let session: ChatSession

    @State private var inputText = ""
    /// 唯一焦点源：UIKit responder 跟随它，不再有两套焦点状态。
    @FocusState private var isInputFocused: Bool
    /// 每次发送 +1，驱动列表重建（不做隐式观察，数据流单向）。
    @State private var revision = 0
    @State private var showTokenUsage = false
    @State private var showTerminal = false
    @State private var showBrowser = false

    var body: some View {
        ZStack {
            // 背景层铺满全屏（含顶栏与底部安全区），列表穿透、控制器与 cell 均透明。
            ThemeBackground(slot: .chat)
            ChatListRepresentable(session: session, revision: revision)
                .ignoresSafeArea(.container, edges: [.top, .bottom])
                .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
        }
        .overlay(alignment: .bottom) {
            // 输入栏外层不加任何背景：底部安全区由列表与背景层穿透。
            ChatInputBar(text: $inputText, focus: $isInputFocused,
                         onDismissKeyboard: dismissKeyboard) { text in
                ChatSendPipeline.submit(ChatSendPipeline.Request(
                    session: session,
                    text: text,
                    attachmentPaths: [],
                    skillName: nil,
                    deepLinkCallback: nil
                ))
                revision += 1
                dismissKeyboard()
            }
            .padding(.horizontal, ChatLayoutMetrics.horizontalInset)
            .padding(.bottom, 8)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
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

    /// 收键盘的唯一入口：点外面、下滑输入栏、发送后都走它，不等隐藏通知、不加延迟。
    private func dismissKeyboard() {
        guard isInputFocused else { return }
        isInputFocused = false
    }

    /// 标题栏交给系统渲染，不自绘背景/渐变（滚到顶部由系统给透明 scrollEdgeAppearance）。
    private var header: some View {
        VStack(spacing: 1) {
            Text(session.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(AppState.shared?.currentModelDisplayName ?? "")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .transaction { $0.animation = nil }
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
