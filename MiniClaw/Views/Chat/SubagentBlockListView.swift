import SwiftUI

/// 把子代理回复渲染成与主列表相同的块级栈。
struct SubagentAssistantBlocksView: View {
    let message: RenderMessage
    /// 会话 ID：解析图片/文件等附属资源用（与主列表一致）。
    let sessionID: UUID
    /// 代理名（头部「✨ 名称」行，与主列表一致）。
    var agentName: String = ""
    /// 该条回复是否仍在流式（决定底部状态行显示「回复中」还是「已完成」）。
    var isStreaming: Bool = false
    @State private var highlightedBlockId: UUID?
    @State private var detailBlock: AssistantBlock?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !agentName.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.yellow)
                    Text(agentName)
                        .font(.system(size: 20, weight: .semibold))
                }
                .padding(.bottom, 6)
            }
            ForEach(message.blocks) { block in
                AssistantBlockView(
                    block: block,
                    message: message,
                    isActiveMessage: false,
                    highlightedBlockId: $highlightedBlockId,
                    detailBlock: $detailBlock
                )
            }
            statusLine
        }
        // 与主列表的块内边距对齐（主列表 cell 左右各 16pt）。
        .padding(.horizontal, 16)
        .padding(.vertical, 2)
    }

    /// 底部状态行：流式中「回复中」，终态「已完成」（与主列表 footer 语义一致）。
    @ViewBuilder private var statusLine: some View {
        HStack(spacing: 6) {
            if isStreaming {
                ProgressView().controlSize(.mini)
                Text("回复中").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
                Text("已完成").font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 6)
    }
}

/// [阶段 5] 子代理任务气泡（主代理指派给子代理的任务，右侧灰色气泡）。
/// 取代原 `MessageBubbleView` 在子代理详情页的唯一调用；只渲染纯文本任务，
/// 不需要旧渲染器的附件/图片/思考/工具链（子代理任务本身也不含这些）。
struct SubagentTaskBubbleView: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 40)
            Text(text)
                .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}
