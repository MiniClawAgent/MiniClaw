import SwiftUI

// MARK: - 长按菜单等价门（消息气泡）

/// 长按菜单的等价门：`key` 相同即视为渲染等价，SwiftUI 跳过子树重建。
/// 工具胶囊菜单以 `blockId` 标识目标、以 `isProcessing` 决定「从此处重跑」分支；
/// 剪贴板内容在点击时才构建，因此**刻意不进 key**，避免流式期间反复失效重建。
struct EquatableMenuGate<Key: Equatable,Content: View>: View,Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content

    nonisolated static func == (lhs: Self,rhs: Self) -> Bool { lhs.key == rhs.key }

    var body: some View { content() }
}

/// 回复气泡长按菜单的等价键：只有这两个字段会改变**渲染结果**（哪些可选动作出现、
/// 是否处于流式禁用态）。被捕获的回复全文刻意排除——复制按钮在点击时才读取它，
/// 流式增长不应触发菜单树重建。
struct ToolMenuKey: Equatable {
    let blockId: UUID
    let processing: Bool
}
