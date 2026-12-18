import UIKit
import SwiftUI
import Combine

/// [S74] live sheet 的唯一数据源：它拿着「点开那一刻的 IndicatorContent」，
/// 但订阅 ChatSessionRuntime / 每个运行中 AssistantBlock 的 objectWillChange，
/// 每次变动都用与列表相同的 ChatSnapshot → RowProjection 重算自己的内容。
/// 这样思考、工具参数流、状态、耗时、输出全是同一条数据链，不另造第二份。
@MainActor
final class ChatLiveSheetModel: ObservableObject {
    @Published private(set) var content: IndicatorContent
    let sessionID: UUID
    private let session: ChatSession
    private var runtime: ChatSessionRuntime?
    private var cancellables = Set<AnyCancellable>()
    private var runtimeCancellable: AnyCancellable?
    private var blockCancellables: [UUID: AnyCancellable] = [:]

    init(content: IndicatorContent, session: ChatSession) {
        self.content = content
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
        let rows = RowProjection.rows(from: ChatSnapshot.sources(session: session, runtime: rt))
        switch content {
        case .thinking(let id, _):
            for row in rows {
                guard case .indicators(let list) = row.kind else { continue }
                if let found = list.first(where: { $0.id == id }),
                   case .thinking(_, _, let text) = found {
                    let next = IndicatorContent.thinking(id: id, text: text)
                    if next != content { content = next }
                    return
                }
            }
        case .tools(let details):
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
    static func present(_ content: IndicatorContent, session: ChatSession, from host: UIViewController) {
        let model = ChatLiveSheetModel(content: content, session: session)
        let controller = UIHostingController(rootView: ChatLiveSheetView(model: model))
        controller.view.backgroundColor = .clear
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .crossDissolve
        host.present(controller, animated: true)
    }
}
