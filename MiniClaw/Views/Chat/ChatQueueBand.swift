import SwiftUI
import UIKit

/// 输入框上方的排队气泡带：只展示 + 回调动作，不碰列表行表/高度/offset。
/// 行高与间距读 `ChatLayoutMetrics`，配件带总高由外层用同一组常量算。
struct ChatQueueBand: View {
    let items: [PendingUserMessage]
    let session: ChatSession

    var body: some View {
        let visible = min(items.count, ChatLayoutMetrics.queueMaxVisibleRows)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
                ForEach(items) { item in
                    row(item)
                }
            }
        }
        .frame(height: CGFloat(visible) * ChatLayoutMetrics.queueRowHeight
            + CGFloat(max(0, visible - 1)) * ChatLayoutMetrics.queueRowSpacing)
    }

    private func row(_ item: PendingUserMessage) -> some View {
        HStack(spacing: 6) {
            Button {
                _ = ChatQueueActions.promote(item, sessionID: session.id, session: session)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.green)
            }
            .buttonStyle(.plain)

            Text(item.text)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)

            Button {
                _ = ChatQueueActions.remove(id: item.id, sessionID: session.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: ChatLayoutMetrics.queueRowHeight)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.gray.opacity(0.5),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button {
                UIPasteboard.general.string = item.text
            } label: {
                Label(String(localized: "copy_action"), systemImage: "doc.on.doc")
            }
            Button {
                _ = ChatQueueActions.edit(item, sessionID: session.id)
            } label: {
                Label(String(localized: "edit_action"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                _ = ChatQueueActions.remove(id: item.id, sessionID: session.id)
            } label: {
                Label(String(localized: "delete_action"), systemImage: "trash")
            }
        }
    }
}
