import Combine

/// 流式订阅与生命周期绑定：只发「来了一帧 / 一轮收尾」两个信号，不碰高度和 offset。
@MainActor
final class ChatStreamBinding {
    private var lifetime = Set<AnyCancellable>()
    private var runtimeSubscriptions = Set<AnyCancellable>()
    private var bound: ObjectIdentifier?

    private let sessionID: UUID
    private let onFrame: () -> Void
    private let onTerminal: () -> Void

    init(sessionID: UUID, onFrame: @escaping () -> Void, onTerminal: @escaping () -> Void) {
        self.sessionID = sessionID
        self.onFrame = onFrame
        self.onTerminal = onTerminal
    }

    func start() {
        AppState.shared?.$chatRuntimes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] runtimes in
                guard let self else { return }
                let runtime = runtimes[self.sessionID]
                let key = runtime.map(ObjectIdentifier.init)
                guard key != self.bound else { return }
                self.bound = key
                self.runtimeSubscriptions.removeAll()
                if let runtime { self.bind(runtime) }
                // runtime 出现 / 消失都做一次全量刷新（终态防裁短）。
                self.onTerminal()
            }
            .store(in: &lifetime)
    }

    private func bind(_ runtime: ChatSessionRuntime) {
        // StreamPipeline 已按 100ms 合批；这里只把「合批后的帧」转成一次刷新。
        runtime.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.onFrame() }
            .store(in: &runtimeSubscriptions)
        runtime.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                if phase == .idle { self?.onTerminal() }
            }
            .store(in: &runtimeSubscriptions)
    }
}
