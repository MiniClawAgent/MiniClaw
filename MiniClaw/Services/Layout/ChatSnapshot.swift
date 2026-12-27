import Foundation

/// 会话状态 → 投影输入的**唯一装配点**。
/// 流式尾行也在这里换成 `ChatSessionRuntime` 的内容，投影本身仍是同一个 `RowProjection`。
enum ChatSnapshot {
    @MainActor
    static func sources(session: ChatSession, runtime: ChatSessionRuntime?) -> [RowSource] {
        session.messages.map { message in
            let base = RowSource.make(from: message)
            guard let runtime, runtime.streamingMessageID == message.id else { return base }
            return RowSource(
                id: base.id,
                role: base.role,
                content: runtime.streamingContent,
                reasoning: runtime.streamingReasoningSegments.map {
                    RowSource.Reasoning(id: $0.id, text: $0.text,
                                        position: $0.position, order: $0.timelineOrder,
                                        index: $0.index,
                                        startedAt: $0.startedAt, endedAt: $0.endedAt)
                },
                tools: runtime.streamingToolEvents.map {
                    RowSource.Tool(id: $0.id, name: $0.name, success: $0.success,
                                   position: $0.position, order: $0.timelineOrder,
                                   detail: ToolDetail(id: $0.id, callID: $0.callID, name: $0.name, success: $0.success,
                                                      arguments: $0.arguments,
                                                      resultText: $0.resultText,
                                                      duration: $0.duration,
                                                      wasInterrupted: $0.wasInterrupted,
                                                      startedAt: $0.timestamp,
                                                      isRunning: $0.isRunning))
                },
                status: base.status,
                headerName: base.headerName,
                attachments: base.attachments,
                headerAvatar: base.headerAvatar,
                suppressesStatus: base.suppressesStatus
            )
        }
    }
}
