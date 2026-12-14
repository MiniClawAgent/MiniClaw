import Foundation

/// 发送消息的**唯一入口**：排队、落库、路由、附件过滤、hints 注入、引擎启动都只在这里发生。
/// UI 与 headless 派发共用它，`AppState` 不再另写一套发送准备。
@MainActor
enum ChatSendPipeline {
    struct Request {
        let session: ChatSession
        let text: String
        /// 已落到会话 attachments/ 目录的相对路径（"attachments/<name>"）。
        let attachmentPaths: [String]
        let skillName: String?
        let deepLinkCallback: (xSuccess: URL?, xError: URL?)?
    }

    /// 发送结果：consumed 表示「消息已被接管」（入队或已启动），调用方据此才清空输入/出队。
    struct Outcome {
        let started: Bool
        let queued: Bool
        let droppedNames: [String]

        var consumed: Bool { started || queued }
    }

    /// 发送前置校验的唯一入口：消费消息前先问它，避免「判定与提交混在一起」丢消息。
    static func canStart() -> Bool {
        AppState.shared?.resolveModelRoutingPlan(for: .main)?.endpoints.first != nil
    }

    @discardableResult
    static func submit(_ request: Request) -> Outcome {
        let session = request.session

        // ① 回复中 / 已暂停：并入队列（唯一排队写入点），落盘后由 drain 续跑。
        if let runtime = AppState.shared?.chatRuntimes[session.id],
           runtime.isResponding || runtime.isPaused {
            AppState.shared?.pendingUserMessages[session.id, default: []].append(
                PendingUserMessage(text: request.text,
                                   attachments: request.attachmentPaths,
                                   skillName: request.skillName)
            )
            PendingMessageStore.shared.save(AppState.shared?.pendingUserMessages[session.id] ?? [],
                                            for: session.id)
            return Outcome(started: false, queued: true, droppedNames: [])
        }

        // ② 路由解析（唯一口径）
        guard let routingPlan = AppState.shared?.resolveModelRoutingPlan(for: .main),
              let firstEndpoint = routingPlan.endpoints.first else {
            return Outcome(started: false, queued: false, droppedNames: [])
        }

        // ③ 附件模态过滤 + 拒收附件的路径 hints（唯一构造点）
        let (allowed, droppedNames, dropped) = AgentRunService.filterAttachments(
            request.attachmentPaths, endpoint: firstEndpoint)
        let enrichedInput = enrich(request.text, droppedPaths: dropped)

        // ④ 用户消息入库并立即落盘
        let userMessage = ChatMessage(role: .user, content: request.text)
        userMessage.session = session
        userMessage.attachments = request.attachmentPaths
        session.messages.append(userMessage)
        session.updatedAt = Date()
        SessionManager.shared.persist(session)

        // ⑤ 首条消息标题（必须在消息入库之后）
        AgentRunService.shared.generateAITitleIfNeeded(session: session, firstUserText: request.text)

        // ⑥ 唯一引擎启动口
        let started = AgentRunService.shared.startRun(
            session: session,
            enrichedInput: enrichedInput,
            userMessageID: userMessage.id,
            routingPlan: routingPlan,
            allowedAttachments: allowed,
            injectedSkill: request.skillName,
            thinkingLevel: session.thinkingLevel,
            deepLinkCallback: request.deepLinkCallback,
            uiHooks: nil
        ) != nil
        return Outcome(started: started, queued: false, droppedNames: droppedNames)
    }

    /// 深链附件数据的落盘（headless 特有；UI 侧附件已由输入栏落好）。
    static func store(deepLinkAttachments: [AppState.DeepLinkAttachment], sessionID: UUID) -> [String] {
        guard !deepLinkAttachments.isEmpty else { return [] }
        let directory = AttachmentRules.directory(for: sessionID)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var paths: [String] = []
        for attachment in deepLinkAttachments {
            let name = AttachmentRules.storedName(for: attachment.fileName)
            do {
                try attachment.data.write(to: directory.appendingPathComponent(name))
                paths.append("attachments/\(name)")
            } catch {
                AppLogger.shared.warn("[Send] 深链附件落盘失败: \(error.localizedDescription)",
                                      category: "Attach")
            }
        }
        return paths
    }

    /// 拒收附件 → 让模型自己用工具读取的路径提示（与旧 UI / headless 语义一致，只留一份）。
    private static func enrich(_ text: String, droppedPaths: [String]) -> String {
        guard !droppedPaths.isEmpty else { return text }
        let guestBase = "/var/MiniClaw/"
        let images = droppedPaths
            .filter { AttachmentKind.from(ext: ($0 as NSString).pathExtension) == .image }
            .map { guestBase + $0 }
        let files = droppedPaths
            .filter { AttachmentKind.from(ext: ($0 as NSString).pathExtension) != .image }
            .map { guestBase + $0 }
        var hints: [String] = []
        if !images.isEmpty {
            hints.append(String(format: String(localized: "vision_unsupported_hint"),
                                images.count,
                                images.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "),
                                images.joined(separator: "\", \"")))
        }
        if !files.isEmpty {
            hints.append(String(format: String(localized: "files_unsupported_hint"),
                                files.count,
                                files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "),
                                files.joined(separator: "\", \"")))
        }
        guard !hints.isEmpty else { return text }
        return text + "\n\n" + String(localized: "sys_note_prefix") + hints.joined(separator: "\n")
    }
}
