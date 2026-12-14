import SwiftUI

/// [2026-12-14] 会话页重写占位：旧实现（24,926 行）已整体移除。
/// 这里只保留导航入口与最小信息，重建新会话页时替换本文件。
struct ChatView: View {
    let session: ChatSession

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hammer")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("会话页重建中")
                .font(.headline)
            Text(session.title)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
