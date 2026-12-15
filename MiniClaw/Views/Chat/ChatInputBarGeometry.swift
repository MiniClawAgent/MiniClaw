import SwiftUI

/// 输入栏几何的**唯一事实**：实测高度 + 顶边在屏幕坐标系的位置。
/// 列表底部 inset 由顶边算出，不再由「键盘遮挡 + 安全区 + 栏高 + 间距」拼凑。
struct ChatInputBarGeometry: Equatable {
    var height: CGFloat = ChatLayoutMetrics.inputBarHeight
    var top: CGFloat = 0
}

struct ChatInputBarGeometryKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue = ChatInputBarGeometry()
    static func reduce(value: inout ChatInputBarGeometry,
                       nextValue: () -> ChatInputBarGeometry) { value = nextValue() }
}
