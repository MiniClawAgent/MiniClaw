import SwiftUI

/// 排队消息的唯一动作出口：改字典 → 落盘 → 必要时走唯一发送入口。
/// 界面不直接碰 AppState 字典，避免多处各自改一份。
@MainActor
enum ChatQueueActions {
    @discardableResult
    static func remove(id: UUID, sessionID: UUID) -> [PendingUserMessage] {
        mutate(sessionID: sessionID) { $0.removeAll { $0.id == id } }
    }

    /// 编辑回填：出队 + 把文字送进输入框（复用既有单一通知通道）。
    @discardableResult
    static func edit(_ item: PendingUserMessage, sessionID: UUID) -> [PendingUserMessage] {
        let rest = remove(id: item.id, sessionID: sessionID)
        // 定向到本会话并带上附件相对路径，避免跨会话污染与编辑后丢附件。
        NotificationCenter.default.post(name: .chatInputAppendRequested, object: nil,
                                        userInfo: ["sessionID": sessionID.uuidString,
                                                   "text": item.text,
                                                   "attachments": item.attachments])
        return rest
    }

    /// 立即发送：空闲直接发；回复中/已暂停先**硬停止**当前回复再发这条（S61 第一档7）。
    /// 先出队再走 ChatSendPipeline，避免同一条消息被再次入队。
    @discardableResult
    static func promote(_ item: PendingUserMessage, sessionID: UUID,
                        session: ChatSession) -> [PendingUserMessage] {
        guard ChatSendPipeline.canStart() else { return items(sessionID: sessionID) }
        let wasBusy = AppState.shared?.chatRuntimes[sessionID] != nil
        let rest = remove(id: item.id, sessionID: sessionID)
        if wasBusy {
            // drainQueue:false —— 不能在这里顺手把别的排队项 drain 掉（刚移除的是用户点的这条）。
            _ = AgentRunService.shared.stopGeneration(session: session, drainQueue: false)
        }
        let outcome = ChatSendPipeline.submit(ChatSendPipeline.Request(
            session: session, text: item.text,
            attachmentPaths: item.attachments, skillName: item.skillName,
            deepLinkCallback: item.deepLinkCallback))
        if !outcome.consumed {
            // 引擎没接管就把队列项放回原位（保持 FIFO 顺序），不丢消息。
            var restored = rest
            restored.insert(item, at: 0)
            AppState.shared?.pendingUserMessages[sessionID] = restored
            PendingMessageStore.shared.save(restored, for: sessionID)
        }
        return items(sessionID: sessionID)
    }

    static func items(sessionID: UUID) -> [PendingUserMessage] {
        AppState.shared?.pendingUserMessages[sessionID] ?? []
    }

    /// 队列改动的唯一写点 + 唯一落盘点。
    private static func mutate(sessionID: UUID,
                               change: (inout [PendingUserMessage]) -> Void) -> [PendingUserMessage] {
        var items = AppState.shared?.pendingUserMessages[sessionID] ?? []
        change(&items)
        AppState.shared?.pendingUserMessages[sessionID] = items
        PendingMessageStore.shared.save(items, for: sessionID)
        return items
    }
}
