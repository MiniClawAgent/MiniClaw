import Foundation
import SwiftUI
import MiniClawKit
import UIKit
import QuickLook
import AVKit


/// 系统共享面板(UIActivityViewController)——「分享」按钮接入的系统自带共享功能。
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// [S148] 可缩放图片的 UIScrollView：初始 1x 时图像视口比 scrollView 窄两侧各 inset；
/// 放大后 zoomView 的 frame 随 zoomScale 变大，可滚到屏幕边（不再有外层 padding 限制）。
private final class PreviewZoomImageScrollView: UIScrollView {
    let zoomImageView: UIImageView
    private let horizontalInset: CGFloat
    private var configuredSize: CGSize = .zero

    init(image: UIImage, horizontalInset: CGFloat) {
        self.horizontalInset = max(0, horizontalInset)
        self.zoomImageView = UIImageView(image: image)
        super.init(frame: .zero)
        zoomImageView.contentMode = .scaleAspectFit
        zoomImageView.isUserInteractionEnabled = true
        addSubview(zoomImageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1, configuredSize != bounds.size else { return }
        configuredSize = bounds.size
        let width = max(1, bounds.width - horizontalInset * 2)
        zoomImageView.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        contentInset = UIEdgeInsets(top: 0, left: horizontalInset, bottom: 0, right: horizontalInset)
        contentSize = zoomImageView.frame.size
        if zoomScale <= 1.001 {
            setContentOffset(CGPoint(x: -horizontalInset, y: 0), animated: false)
        }
    }
}

/// 可缩放图片视图(UIScrollView + UIImageView):
/// - 双指捏合放大(pinch zoom)
/// - 双击恢复适合屏幕尺寸(已放大时);双击放大 2x(适合屏幕尺寸时)
struct PreviewZoomableImageView: UIViewRepresentable {
    let image: UIImage
    /// [S148] 初始（1x）两侧留白。放在 UIScrollView 内容区而非外层 padding：
    /// 缩放后图像可以铺到屏幕两边，不再被 16pt 的容器宽度限制。
    var horizontalInset: CGFloat = 0
    /// 缩放状态变化回调:zoomScale > 1 时 true(用于关闭下滑关闭手势)。
    var onZoomChange: ((Bool) -> Void)? = nil

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = PreviewZoomImageScrollView(image: image, horizontalInset: horizontalInset)
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.decelerationRate = .fast
        scrollView.bouncesZoom = true
        context.coordinator.imageView = scrollView.zoomImageView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.onZoomChange = onZoomChange
        return coordinator
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var onZoomChange: ((Bool) -> Void)?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            onZoomChange?(scrollView.zoomScale > 1.0)
            // [S148] 回到 1x：恢复到两侧 16pt 的初始布局（UIScrollView 缩放后可能把 offset 留在 0）。
            if scrollView.zoomScale <= scrollView.minimumZoomScale + 0.001 {
                let inset = scrollView.contentInset.left
                scrollView.setContentOffset(CGPoint(x: -inset, y: 0), animated: false)
            }
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view as? UIScrollView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale {
                // 双击恢复适合屏幕尺寸
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            } else {
                let rect = PreviewZoomableImageView.zoomRect(forScale: 2.0,
                                                      center: gesture.location(in: gesture.view),
                                                      in: scrollView)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }

    private static func zoomRect(forScale scale: CGFloat, center: CGPoint, in scrollView: UIScrollView) -> CGRect {
        var rect = CGRect.zero
        rect.size.width = scrollView.frame.size.width / scale
        rect.size.height = scrollView.frame.size.height / scale
        rect.origin.x = center.x - rect.size.width / 2
        rect.origin.y = center.y - rect.size.height / 2
        return rect
    }
}

