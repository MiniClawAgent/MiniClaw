import Foundation
import Combine

/// [MCL] MiniClawLink 实验功能门控。默认关闭，唯一开关放在开发者选项。
enum MCLFeature {
    static let enabledKey = "dev.mcl.enabled"
    static let defaultEnabled = false
}

/// [MCL] 首页“本机 / 远程”切换。
enum MCLHomeTab: String, CaseIterable {
    case local
    case remote
}

/// [MCL] 已配对电脑的展示摘要。仅 UI 使用，不含任何密钥。
struct MCLComputerSummary: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let name: String
    let modelName: String
    let isOnline: Bool
}

/// [MCL] 远程会话摘要；第一版只展示普通会话。
struct MCLSessionSummary: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let title: String
    let relativeTime: String
    let isRunning: Bool
    let needsApproval: Bool
}

/// [MCL] 远程首页的工作区分组。
struct MCLWorkspaceGroup: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let name: String
    let sessions: [MCLSessionSummary]
}

/// [MCL] 远程首页的运行时数据（v1 先做空态；M2/M3 接入同步后填充）。
/// 与本地 ChatSession 完全隔离；不写 SessionManager。
@MainActor
final class MCLRuntimeState: ObservableObject {
    static let shared = MCLRuntimeState()

    @Published var computers: [MCLComputerSummary] = []
    @Published var selectedComputerID: String?
    @Published var workspaces: [MCLWorkspaceGroup] = []
    @Published var ungroupedSessions: [MCLSessionSummary] = []

    var selectedComputer: MCLComputerSummary? {
        guard let selectedComputerID else { return computers.first }
        return computers.first(where: { $0.id == selectedComputerID }) ?? computers.first
    }

    private init() {}

    /// 当前远程首页顶部显示：上标题 = 设备名；下标题 = 拉取到的模型名。
    var headerDeviceName: String? {
        selectedComputer?.name
    }

    var headerModelName: String? {
        selectedComputer?.modelName
    }

    /// [MCL] M3：把独立缓存快照装入远程首页（离线时 `isOnline=false`，仍可展示缓存）。
    /// 不触碰本地 SessionManager/ChatSession。
    func apply(snapshot: MCLSnapshot, isOnline: Bool = false) {
        let computer = MCLComputerSummary(
            id: snapshot.hostID,
            name: snapshot.hostName.isEmpty ? snapshot.hostID : snapshot.hostName,
            modelName: snapshot.modelName,
            isOnline: isOnline
        )
        if let index = computers.firstIndex(where: { $0.id == snapshot.hostID }) {
            computers[index] = computer
        } else {
            computers.append(computer)
        }
        selectedComputerID = snapshot.hostID
        workspaces = snapshot.workspaces
        ungroupedSessions = snapshot.ungroupedSessions
    }

    /// [MCL] M3：把一次成功同步的快照写入独立缓存并更新远程首页状态。
    func apply(snapshot: MCLSnapshot, cacheStore: MCLCacheStore, isOnline: Bool = true) throws {
        try cacheStore.save(snapshot)
        apply(snapshot: snapshot, isOnline: isOnline)
    }

    /// [MCL] 清空运行时数据（不删缓存文件；移除/退出登录时另行清理）。
    func reset() {
        computers = []
        selectedComputerID = nil
        workspaces = []
        ungroupedSessions = []
    }
}
