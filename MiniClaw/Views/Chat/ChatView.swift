import SwiftUI

struct ChatView: View {
    let session: ChatSession

    @State private var inputText = ""
    /// 每次发送 +1，驱动列表重建（不做隐式观察，数据流单向）。
    @State private var revision = 0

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
