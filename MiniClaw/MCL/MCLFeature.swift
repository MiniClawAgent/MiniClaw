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

/// [MCL] 远程顶栏连接/工作状态小圆点语义（gray=未连接，green=连接空闲，yellow=执行任务，red=错误）。
enum MCLRemoteConnectionDot: Equatable {
    case disconnected
    case idle
    case busy
    case error

    static func state(phase: MCLConnectionPhase, hasError: Bool, hasActiveTask: Bool) -> MCLRemoteConnectionDot {
        if hasError || phase == .failed { return .error }
        guard phase == .connected else { return .disconnected }
        return hasActiveTask ? .busy : .idle
    }
}

/// [MCL] M3 远程页搜索的纯数据结果（只按会话标题过滤，不改原快照/缓存）。
struct MCLRemoteSearchResults: Equatable {
    let workspaces: [MCLWorkspaceGroup]
    let ungroupedSessions: [MCLSessionSummary]

    var isEmpty: Bool { workspaces.isEmpty && ungroupedSessions.isEmpty }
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
    /// 已装入 runtime 的各电脑最近一份快照；切换电脑时恢复对应列表与在线态。
    private var snapshotsByHost: [String: MCLSnapshot] = [:]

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

    /// [MCL] 当前电脑快照里是否有正在执行或等待审批的远程任务（顶栏黄点依据）。
    var hasActiveRemoteTask: Bool {
        let running: (MCLSessionSummary) -> Bool = { $0.isRunning || $0.needsApproval }
        return workspaces.contains { $0.sessions.contains(where: running) }
            || ungroupedSessions.contains(where: running)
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
        snapshotsByHost[snapshot.hostID] = snapshot
        showSnapshot(for: snapshot.hostID)
    }

    /// [MCL] M3：把一次成功同步的快照写入独立缓存并更新远程首页状态。
    func apply(snapshot: MCLSnapshot, cacheStore: MCLCacheStore, isOnline: Bool = true) throws {
        try cacheStore.save(snapshot)
        apply(snapshot: snapshot, isOnline: isOnline)
    }

    /// [MCL] M3：多电脑切换。只切换 runtime 中已装入的快照；未知 id 保持原选择。
    @discardableResult
    func selectComputer(_ id: String) -> Bool {
        guard computers.contains(where: { $0.id == id }) else { return false }
        selectedComputerID = id
        showSnapshot(for: id)
        return true
    }

    /// [MCL] 手机端忽略配对后，从 runtime 删除该电脑及其快照；若当前选中则切到剩余电脑。
    @discardableResult
    func removeComputer(_ id: String) -> Bool {
        snapshotsByHost.removeValue(forKey: id)
        guard let index = computers.firstIndex(where: { $0.id == id }) else { return false }
        computers.remove(at: index)
        if selectedComputerID == id {
            if let next = computers.first {
                selectedComputerID = next.id
                showSnapshot(for: next.id)
            } else {
                selectedComputerID = nil
                workspaces = []
                ungroupedSessions = []
            }
        }
        return true
    }

    /// [MCL] M3：在当前电脑快照内按标题过滤；空查询返回全部。工作区被过滤空则省略。
    func searchRemote(_ query: String) -> MCLRemoteSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MCLRemoteSearchResults(workspaces: workspaces, ungroupedSessions: ungroupedSessions)
        }
        let matches: (MCLSessionSummary) -> Bool = { $0.title.localizedCaseInsensitiveContains(trimmed) }
        let groups = workspaces.compactMap { workspace -> MCLWorkspaceGroup? in
            let sessions = workspace.sessions.filter(matches)
            guard !sessions.isEmpty else { return nil }
            return MCLWorkspaceGroup(id: workspace.id, name: workspace.name, sessions: sessions)
        }
        return MCLRemoteSearchResults(workspaces: groups, ungroupedSessions: ungroupedSessions.filter(matches))
    }

    private func showSnapshot(for hostID: String) {
        guard let snapshot = snapshotsByHost[hostID] else {
            workspaces = []
            ungroupedSessions = []
            return
        }
        workspaces = snapshot.workspaces
        ungroupedSessions = snapshot.ungroupedSessions
    }

    /// [MCL] 清空运行时数据（不删缓存文件；移除/退出登录时另行清理）。
    func reset() {
        computers = []
        selectedComputerID = nil
        workspaces = []
        ungroupedSessions = []
        snapshotsByHost = [:]
    }
}
