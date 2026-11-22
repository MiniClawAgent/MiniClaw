import Foundation
import SwiftUI
import MiniClawKit
import UIKit
import QuickLook
import AVKit

struct FullscreenImageItem: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 2026-08-12:长按菜单通知监听(「添加到输入框」/「从这里重跑」)。
/// 独立 modifier 承载——直接挂 ChatView body 会触发 type-check 超时。
struct ChatMenuListeners: ViewModifier {
    let onAppend: (String) -> Void
    let onRerun: (UUID) -> Void

    func body(content: Content) -> some View {
        content
            // 通知名字符串与 Kit(AssistantBlockView.swift) 的
            // chatInputAppendRequested / rerunFromToolBlock 常量同值;
            // Kit 常量是 internal,宿主无法引用,这里用字面量构造同名通知。
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("chatInputAppendRequested"))) { note in
                guard let text = note.userInfo?["text"] as? String else {
                    // 运行时打点(2026-08-13):通知到达但 userInfo 缺失 text。
                    AppLogger.shared.warn("ChatMenuListeners: 收到 chatInputAppendRequested 但 userInfo 无 text", category: "ChatInputInject")
                    return
                }
                // 运行时打点(2026-08-13):宿主收到「添加到输入框」通知。
                onAppend(text)
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("rerunFromToolBlock"))) { note in
                guard let blockId = note.userInfo?["blockId"] as? UUID else { return }
                onRerun(blockId)
            }
    }
}

/// 系统共享面板(UIActivityViewController)——「分享」按钮接入的系统自带共享功能。
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 可缩放图片视图(UIScrollView + UIImageView):
/// - 双指捏合放大(pinch zoom)
/// - 双击恢复适合屏幕尺寸(已放大时);双击放大 2x(适合屏幕尺寸时)
struct PreviewZoomableImageView: UIViewRepresentable {
    let image: UIImage
    /// 缩放状态变化回调:zoomScale > 1 时 true(用于关闭下滑关闭手势)。
    var onZoomChange: ((Bool) -> Void)? = nil

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.decelerationRate = .fast
        scrollView.bouncesZoom = true

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.frame = scrollView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.addSubview(imageView)
        context.coordinator.imageView = imageView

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


