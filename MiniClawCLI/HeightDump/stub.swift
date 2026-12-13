import SwiftUI
import Combine
import UIKit
import Foundation
final class AppLogger {
    static let shared = AppLogger()
    init() {}
    init(category: String) {}
    func warn(_ m: String, category: String = "") {}
    func info(_ m: String, category: String = "") {}
    func debug(_ m: String, category: String = "") {}
    func warning(_ m: String, category: String = "") {}
    func error(_ m: String, category: String = "") {}
}

// CLI 侧最小配置替身：只固定默认字号（设备默认 = 1.0 倍），测量仍走 HeightEngine。
@MainActor
final class FontSettings {
    static let shared = FontSettings()
    private init() {}
    func scaledChatInput(_ s: CGFloat) -> CGFloat { s }
    func scaledMessage(_ s: CGFloat) -> CGFloat { s }
    func scaledApp(_ s: CGFloat) -> CGFloat { s }
    var isModified: Bool { false }
}
class SelfSizingCell: UICollectionViewCell {
    static let assistantBlockVerticalChrome: CGFloat = 4
    var committedTextHeight: CGFloat = 0
    var committedFingerprint: Int = 0
    var committedTextWidth: CGFloat = 0
}



// CLI 编译替身：仅用于类型解析，不参与测量
final class NoAnimationCollectionView: UICollectionView { var offsetLocked = false }

// 图源解析替身（CLI 不解析图片，仅为编译）

// 数学块替身：CLI 不渲染数学（corpus 无数学块，见判决文档）；返回 nil ⇒ 走占位高度，与无图分支一致
struct SwiftMathRenderResult { let image: UIImage?; let size: CGSize }
@MainActor final class MathRenderScheduler {
    static let shared = MathRenderScheduler()
    nonisolated func enqueue(_ attachment: Any) {}
}
enum SwiftMathRenderer {
    static func render(latex: String, displayMode: Bool, fontSize: CGFloat) -> SwiftMathRenderResult? { nil }
    static func renderFallback(latex: String, displayMode: Bool, fontSize: CGFloat) -> SwiftMathRenderResult? { nil }
}
func miniClawMediaCacheKey(for source: String) -> String { "" }

// 预览/通知替身（CLI 不打开预览）
extension Notification.Name { static let miniClawOpenURLRequested = Notification.Name("miniClawOpenURLRequested") }
struct ImagePreviewView: SwiftUI.View {
    init(image: UIImage) {}
    var body: some SwiftUI.View { SwiftUI.EmptyView() }
}

// 交互替身（CLI 不响应手势/预览；测量不经过它们）




final class LoggingManager {
    static let shared = LoggingManager()
    func writeRawLine(category: String, level: String, message: String) {}
    func flush() {}
}

extension Notification.Name { static let chatInputAppendRequested = Notification.Name("chatInputAppendRequested") }
final class GlobalAudioPlayer: ObservableObject {
    static let shared = GlobalAudioPlayer()
    @Published var isPlaying = false
    @Published var activeFileURL: URL?
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    func isActive(url: URL) -> Bool { activeFileURL == url }
    func togglePlayPause() {}
    func play(url: URL) {}
    func seek(to t: TimeInterval) {}
}
// 图源解析（纯图片，corpus 无图片块）：CLI 恒返回 nil，不返回假路径
func resolveMiniClawFileURLForNativeText(url: URL) -> URL? { nil }
extension Notification.Name { static let miniClawAttachmentSizeChanged = Notification.Name("miniClawAttachmentSizeChanged") }
struct StreamingHangLogger {
    static let shared = StreamingHangLogger()
    init() {}
    func recordAssignedText(messageId: UUID?, markdown: String, attrLen: Int, path: String, isStreaming: Bool) {}
}
// 交互替身（纯手势，不参与测量）
final class AudioTapGesture: UITapGestureRecognizer {
    var fileURL: URL?
    nonisolated(unsafe) static var expandTapKey = UnsafeRawPointer(bitPattern: 0xA11D10)!
    @objc func handleTap() {}
}
final class VideoTapGesture: UITapGestureRecognizer {
    var fileURL: URL?
    @objc func handleTap() {}
}
