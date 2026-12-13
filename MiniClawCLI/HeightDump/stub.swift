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
enum SelfSizingCell { static let assistantBlockVerticalChrome: CGFloat = 4 }



// CLI 编译替身：仅用于类型解析，不参与测量
final class NoAnimationCollectionView: UICollectionView {}

// 图源解析替身（CLI 不解析图片，仅为编译）
enum MiniClawURLPathDecoding { static func subPathCandidates(for url: URL) -> [String] { [] } }
enum MessageListModel { static var activeSessionId: String? { nil } }
struct MiniClawResource { init?(rawValue: String, sessionID: UUID?) {} }
