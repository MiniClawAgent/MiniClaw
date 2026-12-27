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
        if #available(iOS 16.4, *) {
            // 覆盖窗口自己控制安全区：卡片距屏幕底部 6pt，而不是叠加底部安全区。
            hosting.safeAreaRegions = []
        }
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

/// [MCL] 用 UIKit 核心动画驱动卡片 transform：SwiftUI 只负责内容绘制，
/// 位移在合成层完成，避免每帧重新布局/重绘卡片导致掉帧。
struct MCLAnimatedCardContainer: UIViewControllerRepresentable {
    let content: MCLEasyPairSheet
    let presented: Bool

    final class Coordinator {
        var hosting: UIHostingController<MCLEasyPairSheet>?
        var lastPresented: Bool?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let parent = UIViewController()
        parent.view.backgroundColor = .clear
        let hosting = UIHostingController(rootView: content)
        if #available(iOS 16.4, *) {
            hosting.safeAreaRegions = []
        }
        hosting.view.backgroundColor = .clear
        parent.addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        parent.view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
        ])
        hosting.didMove(toParent: parent)
        context.coordinator.hosting = hosting
        context.coordinator.lastPresented = presented
        hosting.view.transform = presented ? .identity : CGAffineTransform(translationX: 0, y: 520)
        return parent
    }

    func updateUIViewController(_ parent: UIViewController, context: Context) {
        guard let hosting = context.coordinator.hosting else { return }
        hosting.rootView = content
        guard context.coordinator.lastPresented != presented else { return }
        context.coordinator.lastPresented = presented
        let target: CGAffineTransform = presented ? .identity : CGAffineTransform(translationX: 0, y: 520)
        // .beginFromCurrentState：若动画中途被关闭/重开，从当前位移平滑接续。
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.82,
                       initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
            hosting.view.transform = target
        }
    }
}

/// [MCL] 全局自动配对：任意 App 界面收到附近电脑广播时，从底部弹出配对卡片。
/// 授权弹窗（工具确认 / ask_user）出现时让位；广播关闭时自动收起。
/// TEMP(2026-12-27)：10 分钟忽略暂时停用，关闭/下拉只隐藏当前 pairingNonce，
/// 下一轮新广播（新 nonce）仍会弹出；后期恢复 Host 级 10 分钟忽略。
struct MCLGlobalPairingOverlay: View {
    let windowModel: MCLPairingOverlayWindowModel

    @AppStorage(MCLFeature.enabledKey) private var mclEnabled = MCLFeature.defaultEnabled
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var connection = MCLConnectionController.shared
    @ObservedObject private var discovery = MCLDiscovery.shared
    @ObservedObject private var confirmBridge = ToolConfirmationBridge.shared
    @ObservedObject private var askUserBroker = AskUserBroker.shared
    @State private var pairingHost: MCLDiscoveredHost?
    @State private var hiddenPairingNonce: String?
    /// 用于渲染/动画的卡片内容；隐藏后保留到下一次弹出，保证收起动画完整。
    @State private var displayedHost: MCLDiscoveredHost?
    @State private var cardPresented = false

    private var isAuthBlocked: Bool {
        !confirmBridge.pendingItems.isEmpty || askUserBroker.active != nil
    }

    private var isCardVisible: Bool {
        pairingHost != nil && !isAuthBlocked && mclEnabled && connection.pairedDevices.isEmpty
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(cardPresented ? 0.55 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { /* 点击遮罩不关闭；只有关闭按钮/下拉忽略或广播结束才收起 */ }
                .animation(.easeOut(duration: 0.2), value: cardPresented)

            if let host = displayedHost {
                MCLAnimatedCardContainer(
                    content: MCLEasyPairSheet(host: host, onCancel: {
                        dismissCurrent()
                    }, onConnected: {
                        setPairingHost(nil)
                    }),
                    presented: cardPresented
                )
                    .id(host.pairingNonce)
                    .frame(height: 400)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                    .allowsHitTesting(cardPresented)
                    .accessibilityHidden(!cardPresented)
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            updateCardPresentation()
        }
        .onDisappear {
            windowModel.acceptsTouches = false
            cardPresented = false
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
            updateCardPresentation()
        }
        .onChange(of: pairingHost?.pairingNonce) { _ in
            updateCardPresentation()
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            if mclEnabled { connection.refreshPairedDevices() }
            syncAutoDiscovery()
        }
    }

    private func syncAutoDiscovery() {
        let automatic = mclEnabled && connection.pairedDevices.isEmpty
        discovery.setAutoDiscovery(automatic)
        if !automatic {
            setPairingHost(nil)
            hiddenPairingNonce = nil
        }
        considerAutoPair()
    }

    private func considerAutoPair() {
        guard mclEnabled, connection.pairedDevices.isEmpty else {
            setPairingHost(nil)
            return
        }
        if let current = pairingHost {
            if discovery.hosts.contains(where: { $0.pairingNonce == current.pairingNonce }) {
                return
            }
            // 电脑配对广播关闭：允许收起卡片（这是唯一不依赖用户关闭的自动收起原因）。
            setPairingHost(nil)
        }
        guard let candidate = discovery.hosts.first(where: {
            $0.canOneClickPair && $0.pairingNonce != hiddenPairingNonce
        }) else {
            return
        }
        setPairingHost(candidate)
    }

    /// 右上角关闭与下拉都走这里：TEMP 只隐藏当前 pairingNonce，不做 10 分钟持久化忽略。
    private func dismissCurrent() {
        guard let host = pairingHost else { return }
        hiddenPairingNonce = host.pairingNonce
        setPairingHost(nil)
        considerAutoPair()
    }

    /// 显式用动画事务切换卡片，确保从底部弹起/收回的 transition 真正执行。
    private func setPairingHost(_ next: MCLDiscoveredHost?) {
        pairingHost = next
    }

    /// 显式驱动卡片 y 偏移：新广播先从屏幕底部之外出现，再用 spring 升到最终位置。
    private func updateCardPresentation() {
        windowModel.acceptsTouches = isCardVisible
        guard isCardVisible, let host = pairingHost else {
            if cardPresented {
                cardPresented = false
            }
            return
        }
        let changedHost = displayedHost?.pairingNonce != host.pairingNonce
        if changedHost {
            displayedHost = host
            cardPresented = false
        }
        guard !cardPresented || changedHost else { return }
        // 先让新卡片在屏幕外完成一次布局，再在下一帧以动画升到屏幕内。
        DispatchQueue.main.async {
            cardPresented = true
        }
    }
}
