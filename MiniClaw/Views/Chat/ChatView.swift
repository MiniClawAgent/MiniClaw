import SwiftUI

struct ChatView: View {
    let session: ChatSession

    var body: some View {
        ChatListRepresentable(session: session)
            .navigationTitle(session.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// SwiftUI 只做宿主，列表与滚动全部由 UIKit 侧按单一权威消费 RowTable。
private struct ChatListRepresentable: UIViewControllerRepresentable {
    let session: ChatSession

    func makeUIViewController(context: Context) -> ChatListController {
        ChatListController(session: session, style: .current())
    }

    func updateUIViewController(_ uiViewController: ChatListController, context: Context) {}
}
