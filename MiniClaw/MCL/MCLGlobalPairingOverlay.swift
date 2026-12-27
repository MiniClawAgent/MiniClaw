import SwiftUI
import UIKit

/// [MCL] 根层配对卡片的状态：只让覆盖窗口在卡片实际可见时接收触摸。
final class MCLPairingOverlayWindowModel {
    var acceptsTouches = false
}

/// [MCL] 透明覆盖窗口：层级低于系统弹窗，高于 App 自身的导航/全屏设置页。
/// 没有卡片时 hitTest 全部穿透，不挡住原界面操作。
final class MCLPassThroughOverlayWindow: UIWindow {
    var acceptsTouchesProvider: (() -> Bool)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard acceptsTouchesProvider?() == true else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// [MCL] 全局配对卡片的窗口管理器：在任意 App 页面（包括全屏设置）之上呈现。
@MainActor
final class MCLPairingOverlayWindowManager {
    static let shared = MCLPairingOverlayWindowManager()
    private let model = MCLPairingOverlayWindowModel()
    private var window: MCLPassThroughOverlayWindow?

    func attach(to scene: UIWindowScene) {
        if let window, window.windowScene === scene { return }
        let root = MCLGlobalPairingOverlay(windowModel: model)
        let hosting = UIHostingController(rootView: root)
        hosting.view.backgroundColor = .clear
        let overlay = MCLPassThroughOverlayWindow(windowScene: scene)
        overlay.windowLevel = UIWindow.Level.alert - 1
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.rootViewController = hosting
        overlay.acceptsTouchesProvider = { [weak model] in model?.acceptsTouches ?? false }
        overlay.isHidden = false
        window = overlay
    }
}

/// 挂在 ContentView 背景上的安装锚点：拿到 windowScene 后创建一次覆盖窗口。
struct MCLPairingOverlayWindowAnchor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> AnchorController {
        AnchorController()
    }

    func updateUIViewController(_ uiViewController: AnchorController, context: Context) {
        uiViewController.attachIfPossible()
    }

    final class AnchorController: UIViewController {
        override func loadView() {
            let view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            self.view = view
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfPossible()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            attachIfPossible()
        }

        func attachIfPossible() {
            guard let scene = view.window?.windowScene else { return }
            MCLPairingOverlayWindowManager.shared.attach(to: scene)
        }
    }
}

/// [MCL] 全局自动配对：任意 App 界面收到附近电脑广播时，从底部弹出配对卡片。
/// 授权弹窗（工具确认 / ask_user）出现时让位；关闭或下拉忽略该 Host 10 分钟；
/// 广播关闭时自动收起，用户未关闭且广播仍存在时不会自行消失。
struct MCLGlobalPairingOverlay: View {
    let windowModel: MCLPairingOverlayWindowModel

    @AppStorage(MCLFeature.enabledKey) private var mclEnabled = MCLFeature.defaultEnabled
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var connection = MCLConnectionController.shared
    @ObservedObject private var discovery = MCLDiscovery.shared
    @ObservedObject private var confirmBridge = ToolConfirmationBridge.shared
    @ObservedObject private var askUserBroker = AskUserBroker.shared
    @State private var pairingHost: MCLDiscoveredHost?
    @State private var suppressionWakeAt: Date?
    private let dismissals = MCLPairingDismissalStore()

    private var isAuthBlocked: Bool {
        !confirmBridge.pendingItems.isEmpty || askUserBroker.active != nil
    }

    private var isCardVisible: Bool {
        pairingHost != nil && !isAuthBlocked && mclEnabled && connection.pairedDevices.isEmpty
    }

    var body: some View {
        Group {
            if isCardVisible, let host = pairingHost {
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.42)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { /* 点击遮罩不关闭；只有关闭按钮/下拉忽略或广播结束才收起 */ }
                    MCLEasyPairSheet(host: host, onCancel: {
                        dismissCurrent()
                    }, onConnected: {
                        pairingHost = nil
                        refreshSuppressionWake()
                    })
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .transition(.opacity)
            } else {
                Color.clear
                    .ignoresSafeArea()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.22), value: isCardVisible)
        .onAppear {
            windowModel.acceptsTouches = isCardVisible
            refreshSuppressionWake()
        }
        .onDisappear {
            windowModel.acceptsTouches = false
        }
        .task {
            if mclEnabled { connection.refreshPairedDevices() }
            syncAutoDiscovery()
        }
        .onChange(of: mclEnabled) { enabled in
            if enabled { connection.refreshPairedDevices() }
            syncAutoDiscovery()
        }
        .onChange(of: connection.pairedDevices) { _ in
            syncAutoDiscovery()
        }
        .onChange(of: discovery.hosts) { _ in
            considerAutoPair()
        }
        .onChange(of: isAuthBlocked) { blocked in
            if !blocked { considerAutoPair() }
        }
        .onChange(of: isCardVisible) { visible in
            windowModel.acceptsTouches = visible
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            if mclEnabled { connection.refreshPairedDevices() }
            syncAutoDiscovery()
        }
        .task(id: suppressionWakeAt) {
            guard let wakeAt = suppressionWakeAt else { return }
            let delay = wakeAt.timeIntervalSinceNow
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            considerAutoPair(now: Date())
            refreshSuppressionWake(now: Date())
        }
    }

    private func syncAutoDiscovery() {
        let automatic = mclEnabled && connection.pairedDevices.isEmpty
        discovery.setAutoDiscovery(automatic)
        if !automatic { pairingHost = nil }
        considerAutoPair()
        refreshSuppressionWake()
    }

    private func considerAutoPair(now: Date = Date()) {
        guard mclEnabled, connection.pairedDevices.isEmpty else {
            pairingHost = nil
            refreshSuppressionWake(now: now)
            return
        }
        if let current = pairingHost {
            if discovery.hosts.contains(where: { $0.pairingNonce == current.pairingNonce }) {
                refreshSuppressionWake(now: now)
                return
            }
            // 电脑配对广播关闭：允许收起卡片（这是唯一不依赖用户关闭的自动收起原因）。
            pairingHost = nil
        }
        guard let candidate = discovery.hosts.first(where: {
            $0.canOneClickPair && !dismissals.isDismissed(hostID: $0.hostID, now: now)
        }) else {
            refreshSuppressionWake(now: now)
            return
        }
        pairingHost = candidate
        refreshSuppressionWake(now: now)
    }

    /// 右上角关闭与下拉都走这里：忽略该 Host 的配对请求 10 分钟。
    private func dismissCurrent() {
        guard let host = pairingHost else { return }
        let now = Date()
        dismissals.dismiss(hostID: host.hostID, now: now)
        pairingHost = nil
        refreshSuppressionWake(now: now)
        considerAutoPair(now: now)
    }

    private func refreshSuppressionWake(now: Date = Date()) {
        let next = dismissals.nextExpiry(now: now)
        if next != suppressionWakeAt { suppressionWakeAt = next }
    }
}
