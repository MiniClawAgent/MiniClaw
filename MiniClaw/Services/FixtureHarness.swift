import Foundation

/// [2026-12-14 会话页重写] 夹具从 975 行收缩为最小实现：
/// 只保留首页/诊断页仍读取的静态开关，不再具备播种、截图、注入能力。
enum FixtureHarness {
    static var isActive: Bool { false }
    static var fixedModelName: String { "" }
    static var frozenRelativeTime: String? { nil }
    static var homeOnlySessions: [ChatSession]? { nil }
    static var matrixSessionID: UUID? { nil }
    nonisolated(unsafe) static var sendTextAcked = false
    static let sendTextNotification = Notification.Name("fixture.sendText")
    static let resumeNotification = Notification.Name("fixture.resume")
    static let stopRunNotification = Notification.Name("fixture.stopRun")
    static let presentSubagentNotification = Notification.Name("fixture.presentSubagent")
    static let presentDiagnosticsNotification = Notification.Name("fixture.presentDiagnostics")
    static let openThinkingCardNotification = Notification.Name("fixture.openThinkingCard")
    static let closeThinkingCardNotification = Notification.Name("fixture.closeThinkingCard")
    static func bootstrap(appState: AppState) {}
}
