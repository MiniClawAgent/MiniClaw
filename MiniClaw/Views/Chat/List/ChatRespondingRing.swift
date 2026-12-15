import UIKit

/// 「回复中」的带缺口绿色旋转环：状态行动画的**唯一来源**。
/// 用 CAShapeLayer + 无限旋转动画，不依赖 SwiftUI、不参与行高计算、不改绘制表。
final class ChatRespondingRing: UIView {
    private static let animationKey = "chat.responding.spin"
    private let arc = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        arc.fillColor = nil
        arc.strokeColor = UIColor.systemGreen.cgColor
        arc.lineWidth = 2
        arc.lineCap = .round
        layer.addSublayer(arc)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        arc.frame = bounds
        let radius = (min(bounds.width, bounds.height) - arc.lineWidth) / 2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        // 72% 的圆 + 28% 缺口，从 12 点方向起画；圆角线帽让缺口两端圆润。
        arc.path = UIBezierPath(arcCenter: center, radius: radius,
                                startAngle: -.pi / 2,
                                endAngle: -.pi / 2 + .pi * 2 * 0.72,
                                clockwise: true).cgPath
    }

    /// 幂等：复用/多次提交不会反复重启动画造成抖动。
    func start() {
        guard arc.animation(forKey: Self.animationKey) == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 2
        spin.duration = 0.9
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        arc.add(spin, forKey: Self.animationKey)
    }

    func stop() {
        arc.removeAnimation(forKey: Self.animationKey)
    }
}
