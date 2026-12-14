import UIKit

/// [2026-12-14 会话页重写] 列表已整体删除；渲染层仍需要识别「承载它的 cell/collection」。
/// 这里保留最小类型定义，供 Render 层的 `as?` 判断使用，不再承担任何布局职责。
final class NoAnimationCollectionView: UICollectionView {
    /// 附件尺寸变化期间锁住 offset，避免表格/图片加载时跳动。
    var offsetLocked = false
    var hasActiveTextSelection = false
    var onAutoScrollStep: ((CGPoint) -> Void)?
    func stopSelectionAutoScroll() {}
    func updateSelectionAutoScroll(touchPoint: CGPoint) {}
}

/// [2026-12-14] 旧列表布局已删除；渲染层只做 `as?` 类型判断与 `deferSelfSizing` 读取。
final class MessageListLayout: UICollectionViewLayout {
    var deferSelfSizing = false
    func isStreamingCell(_ index: Int) -> Bool { false }
}

extension Notification.Name {
    static let miniClawAttachmentSizeChanged = Notification.Name("miniClaw.attachmentSizeChanged")
    static let chatInputAppendRequested = Notification.Name("chat.input.appendRequested")
    static let rerunFromToolBlock = Notification.Name("chat.rerunFromToolBlock")
    static let thinkingBlockToggled = Notification.Name("chat.thinkingBlockToggled")
}

final class SelfSizingCell: UICollectionViewCell {
    var contentKey: String?
    var committedTextHeight: CGFloat = 0
    var committedTextWidth: CGFloat = 0
    var committedFingerprint: UInt64 = 0
    var engineTextHeight: CGFloat = 0
    var engineTextContentKey: String?
    var engineTextValid = false
    func clearCachedHeight() {}
}
