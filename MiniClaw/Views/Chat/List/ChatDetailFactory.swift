import UIKit
import SwiftUI
import Combine

/// [S74] live sheet 的唯一数据源：它拿着「点开那一刻的 IndicatorContent」，
/// 但订阅 ChatSessionRuntime / 每个运行中 AssistantBlock 的 objectWillChange，
/// 每次变动都用与列表相同的 ChatSnapshot → RowProjection 重算自己的内容。
/// 这样思考、工具参数流、状态、耗时、输出全是同一条数据链，不另造第二份。
struct ThinkingTiming {
    let startedAt: Date?
    let endedAt: Date?
    let messageIsStreaming: Bool
}

@MainActor
final class ChatLiveSheetModel: ObservableObject {
    @Published private(set) var content: IndicatorContent
    let sessionID: UUID
    private let session: ChatSession
    private var runtime: ChatSessionRuntime?
    private var cancellables = Set<AnyCancellable>()
    private var runtimeCancellable: AnyCancellable?
    private var blockCancellables: [UUID: AnyCancellable] = [:]
    /// [S86] 点击时用户点的是哪一张工具卡（打开后先定位到它，其它同轮工具可左右滑）。
    let anchorToolID: UUID?

    init(content: IndicatorContent, session: ChatSession, anchorToolID: UUID? = nil) {
        self.content = content
        self.anchorToolID = anchorToolID
        self.session = session
        self.sessionID = session.id
        bindRuntime()
        session.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        AppState.shared?.$chatRuntimes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.bindRuntime()
                self?.refresh()
            }
            .store(in: &cancellables)
    }

    private func bindRuntime() {
        let now = AppState.shared?.chatRuntimes[session.id]
        if let now, let runtime, now === runtime {
            observeToolBlocks()
            return
        }
        runtime = now
        runtimeCancellable = nil
        blockCancellables.removeAll()
        if let now {
            runtimeCancellable = now.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
        }
        observeToolBlocks()
    }

    private func observeToolBlocks() {
        guard let runtime else { return }
        for exec in runtime.streamingToolExecutions {
            let id = exec.block.id
            guard blockCancellables[id] == nil else { continue }
            blockCancellables[id] = exec.block.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
        }
    }

    private func refresh() {
        guard let rt = runtime ?? AppState.shared?.chatRuntimes[session.id] else { return }
        let rows = RowProjection.rows(from: ChatSnapshot.sources(session: session, runtime: rt), showThinking: SettingsStore.shared.settings.chat.showThinking,
                                      compactAnchorID: session.compactAnchorID)
        switch content {
        case .thinking(let id, _):
            for row in rows {
                guard case .indicators(let list) = row.kind else { continue }
                if let found = list.first(where: { $0.id == id }),
                   case .thinking(_, _, let text, _, _, _) = found {
                    let next = IndicatorContent.thinking(id: id, text: text)
                    if next != content { content = next }
                    return
                }
            }
        case .replyStatus(let messageID, _):
            // [S203] 状态快照随 message（session）变化更新：完成/停止/暂停/出错后重读到最新状态。
            if let row = rows.first(where: { $0.id == "\(messageID.uuidString):status" }),
               case .status(let latest) = row.kind {
                let next = IndicatorContent.replyStatus(messageID: messageID, status: latest)
                if next != content { content = next }
            }
        case .tools(let details):
            // [S86] 找到当前这组所在 row 的整组工具，整组替换（同轮新工具出现时也会加进来）。
            var groupByID: [UUID: [ToolDetail]] = [:]
            for row in rows {
                guard case .indicators(let list) = row.kind else { continue }
                let groupTools = list.compactMap {
                    if case .tool(let detail) = $0 { return detail }
                    return nil
                }
                if groupTools.isEmpty { continue }
                for detail in groupTools { groupByID[detail.id] = groupTools }
            }
            if let anchor = details.first, let group = groupByID[anchor.id] {
                if group != details { content = .tools(group) }
            } else {
                var found: [UUID: ToolDetail] = [:]
                for row in rows {
                    guard case .indicators(let list) = row.kind else { continue }
                    for item in list {
                        if case .tool(let detail) = item { found[detail.id] = detail }
                    }
                }
                let next = details.map { found[$0.id] ?? $0 }
                if next != details { content = .tools(next) }
            }
        }
    }

    /// [S78] 思考状态行/耗时：优先读 runtime 的流式思考段，没有就回落到已落盘 message 里的思考段。
    func thinkingTiming(for id: UUID) -> ThinkingTiming {
        if let rt = runtime, let seg = rt.streamingReasoningSegments.first(where: { $0.id == id }) {
            let msg = session.messages.first(where: { $0.id == rt.streamingMessageID })
            return ThinkingTiming(startedAt: seg.startedAt, endedAt: seg.endedAt,
                                  messageIsStreaming: msg?.isStreaming ?? false)
        }
        for message in session.messages {
            if let seg = message.reasoningSegments.first(where: { $0.id == id }) {
                return ThinkingTiming(startedAt: seg.startedAt, endedAt: seg.endedAt,
                                      messageIsStreaming: message.isStreaming)
            }
        }
        return ThinkingTiming(startedAt: nil, endedAt: nil, messageIsStreaming: false)
    }

    /// [S79] 思考卡片副标题：模型名 · 思考强度（数据来自当前会话，沿用会话 header 的 modelName/thinkingLevel）。
    var thinkingDescriptor: String {
        let name = session.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let level = session.thinkingLevel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { return level }
        return level.isEmpty ? name : "\(name) · \(level)"
    }

    /// [S86] 打开时定位到用户点的那张工具卡；找不到就第一张。
    var initialPageIndex: Int {
        guard let anchorToolID, case .tools(let details) = content,
              let index = details.firstIndex(where: { $0.id == anchorToolID }) else { return 0 }
        return index
    }

    func liveBlock(for id: UUID) -> AssistantBlock? {
        runtime?.streamingToolExecutions.first { $0.block.id == id }?.block
    }

    func liveStatus(for detail: ToolDetail) -> ToolBlockStatus? {
        liveBlock(for: detail.id)?.toolStatus
    }
}

@MainActor
enum ChatDetailFactory {
    /// [S74] 点击指示器 → 旧版 ToolCardOverlay 那种「暗化 + 60% 屏高实体卡片」，
    /// 不再是系统 page sheet 的导航栏 + 纯文本节。presentation 走 overFullScreen，
    /// 卡片的圆角/阴影/左右分页都由 SwiftUI 自己画。
    static func present(_ content: IndicatorContent, session: ChatSession, from host: UIViewController,
                        anchorToolID: UUID? = nil) {
        let model = ChatLiveSheetModel(content: content, session: session, anchorToolID: anchorToolID)
        let controller = UIHostingController(rootView: ChatLiveSheetView(model: model))
        controller.view.backgroundColor = .clear
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .crossDissolve
        host.present(controller, animated: true)
    }
}
