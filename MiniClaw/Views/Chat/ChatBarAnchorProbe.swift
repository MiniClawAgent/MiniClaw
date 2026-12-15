import SwiftUI
import UIKit

/// 放在输入栏背景里的零尺寸探针：用 UIKit 的窗口坐标量顶边，直接写入几何事实源。
/// 不再依赖 SwiftUI 的 GeometryReader + preference 链（在 overlay 分支上不可靠）。
struct ChatBarAnchorProbe: UIViewRepresentable {
    let viewport: ChatViewportMetrics

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        viewport.anchorView = view
        view.onLayout = { [weak view] in
            guard let view, view.window != nil else { return }
            let top = view.convert(view.bounds, to: nil).minY
            MainActor.assumeIsolated { viewport.update(top: top) }
        }
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        guard view.window != nil else { return }
        viewport.anchorView = view
        viewport.update(top: view.convert(view.bounds, to: nil).minY)
    }

    final class ProbeView: UIView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }
}
