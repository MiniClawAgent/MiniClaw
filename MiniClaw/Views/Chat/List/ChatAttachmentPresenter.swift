import UIKit

/// cell 上的 attachment 子视图同步器：按 TextKit 给出的 boundingRect 摆视图，
/// 用内容指纹复用（流式每帧重建属性串也不闪），不参与高度/宽度/offset 决策。
@MainActor
final class ChatAttachmentPresenter {
    private var views: [String: UIView] = [:]

    func sync(host: UIView, layout: TextKitLayout?, rect: CGRect) {
        guard let layout else { clear(); return }
        let items = layout.attachmentFrames(in: rect)
        var active = Set<String>()
        for (index, item) in items.enumerated() {
            // 带出现序号：同一消息里两个内容相同的代码块不能撞 key（参考的 slot cache 同理）。
            let key = "\(index):\(item.attachment.key)"
            active.insert(key)
            let view: UIView
            if let existing = views[key] {
                view = existing
                ChatAttachmentViews.update(existing, with: item.attachment)
            } else {
                view = ChatAttachmentViews.make(item.attachment)
                views[key] = view
                host.addSubview(view)
            }
            view.frame = item.frame
        }
        let stale = views.filter { !active.contains($0.key) }
        for (key, view) in stale {
            view.removeFromSuperview()
            views.removeValue(forKey: key)
        }
    }

    func clear() {
        views.values.forEach { $0.removeFromSuperview() }
        views.removeAll()
    }
}
