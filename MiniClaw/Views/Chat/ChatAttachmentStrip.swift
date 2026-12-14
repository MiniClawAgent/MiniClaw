import SwiftUI

/// 输入栏上方的已选附件预览条：只展示与删除，落盘由 ChatAttachmentStore 负责。
struct ChatAttachmentStrip: View {
    @Binding var attachments: [InputAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ChatLayoutMetrics.queueRowSpacing) {
                ForEach(attachments) { attachment in
                    chip(attachment)
                }
            }
        }
        .frame(height: ChatLayoutMetrics.queueRowHeight)
    }

    private func chip(_ attachment: InputAttachment) -> some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.kind.icon)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
            Text(attachment.fileName)
                .font(.system(size: 12))
                .lineLimit(1)
            Button {
                ChatAttachmentStore.remove(attachment)
                attachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: ChatLayoutMetrics.queueRowHeight)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
