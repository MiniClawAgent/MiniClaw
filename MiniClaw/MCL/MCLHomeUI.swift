import SwiftUI
import UIKit

/// [MCL] 开发者选项总开关打开后的首页底部 Dock：
/// 四个按钮 = 创建会话｜本机、远程｜搜索。整体复用 `ChatGlass` 单一玻璃源。
/// 唐唐 2026-12-27 要求：按 1-2-1 摆放（左创建、中本机/远程、右搜索，不要连在一起），
/// 底边距对齐参考系统 tabbar：忽略底部安全区后距屏幕底 20pt；
/// 三岛间距 10pt、两侧圆形 50pt 不变，中间岛吃掉剩余宽度占满整行。
struct MCLHomeDock: View {
    let activeTab: MCLHomeTab
    let onNewSession: () -> Void
    let onSelectTab: (MCLHomeTab) -> Void
    let onSearch: () -> Void

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                sideButton(systemImage: "plus",
                           label: String(localized: "mcl_new_session_button"),
                           action: onNewSession)
                modeSwitch
                sideButton(systemImage: "magnifyingglass",
                           label: String(localized: "mcl_search_button"),
                           action: onSearch)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func sideButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ChatGlass.apply(
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle()),
                cornerRadius: 25
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }

    private var modeSwitch: some View {
        ChatGlass.apply(
            HStack(spacing: 0) {
                tabButton(.local, title: String(localized: "mcl_home_tab_local"))
                tabButton(.remote, title: String(localized: "mcl_home_tab_remote"))
            }
            .padding(4)
            .frame(maxWidth: .infinity),
            cornerRadius: 28
        )
        .frame(height: 56)
    }

    private func tabButton(_ tab: MCLHomeTab, title: String) -> some View {
        let selected = activeTab == tab
        return Button {
            onSelectTab(tab)
        } label: {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background {
                    if selected {
                        Capsule().fill(Color.primary.opacity(0.12))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// [MCL] 远程首页顶部中轴：上标题 = 状态灯 + harness/agent 名，下标题 = 设备名称。
/// 无双击/展开动作，不画 chevron；视觉沿用 AppHeaderTitlePills 的两层 ChatGlass 胶囊。
struct MCLRemoteHeaderPills: View {
    let agentName: String
    let deviceName: String
    @ObservedObject private var connection = MCLConnectionController.shared
    @ObservedObject private var state = MCLRuntimeState.shared

    private var dot: MCLRemoteConnectionDot {
        MCLRemoteConnectionDot.state(
            phase: connection.phase,
            hasError: connection.statusDetail != nil,
            hasActiveTask: state.hasActiveRemoteTask
                || !connection.pendingApprovals.isEmpty
                || !connection.pendingQuestions.isEmpty
        )
    }

    private var dotColor: Color {
        switch dot {
        case .disconnected: return .gray
        case .idle: return .green
        case .busy: return .yellow
        case .error: return .red
        }
    }

    private var dotAccessibility: String {
        switch dot {
        case .disconnected: return String(localized: "mcl_remote_connection_disconnected")
        case .idle: return String(localized: "mcl_remote_connection_idle")
        case .busy: return String(localized: "mcl_remote_connection_busy")
        case .error: return String(localized: "mcl_remote_connection_error")
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            pill(agentName,
                 font: .system(size: 13, weight: .semibold),
                 horizontalPadding: 10, verticalPadding: 4,
                 statusColor: dotColor, statusAccessibility: dotAccessibility)
            pill(deviceName,
                 font: .system(size: 10, weight: .medium),
                 horizontalPadding: 8, verticalPadding: 2.5)
        }
        .transaction { $0.animation = nil }
    }

    private func pill(_ title: String, font: Font,
                      horizontalPadding: CGFloat, verticalPadding: CGFloat,
                      statusColor: Color? = nil, statusAccessibility: String? = nil) -> some View {
        ChatGlass.apply(
            HStack(spacing: 6) {
                if let statusColor {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(font)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding),
            cornerRadius: 14
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusAccessibility.map { "\(title) · \($0)" } ?? title)
    }
}

/// [MCL] 远程首页：工作区会话列表 = 当前电脑最近一次快照（在线或离线缓存）。
struct MCLRemoteHomeView: View {
    @ObservedObject private var state = MCLRuntimeState.shared
    @ObservedObject private var connection = MCLConnectionController.shared

    var body: some View {
        Group {
            if state.selectedComputer != nil {
                workspaceList
            } else {
                unconnectedView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { MCLRemoteSessionStore.shared.activate() }
    }

    private var workspaceList: some View {
        MCLRemoteSessionList(
            hostID: state.selectedComputer?.id ?? "",
            workspaces: state.workspaces,
            ungroupedSessions: state.ungroupedSessions,
            bottomSpacerHeight: 96,
            syncErrorDetail: connection.statusDetail,
            isOffline: state.selectedComputer?.isOnline == false
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unconnectedView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "desktopcomputer")
                .font(.system(size: 42, weight: .regular))
                .foregroundStyle(.secondary)
            Text(String(localized: "mcl_remote_unconnected_title"))
                .font(.headline)
            Text(String(localized: "mcl_remote_unconnected_desc"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// [MCL] 远程页内联搜索：只在当前电脑快照的会话标题中过滤，不跳二级页。
struct MCLRemoteSearchResultsView: View {
    @ObservedObject private var state = MCLRuntimeState.shared
    let query: String

    private var results: MCLRemoteSearchResults { state.searchRemote(query) }

    var body: some View {
        Group {
            if state.selectedComputer == nil {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "mcl_remote_unconnected_title")).font(.headline)
                    Text(String(localized: "mcl_remote_unconnected_desc"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        Text(String(localized: "mcl_remote_empty_sessions"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(format: String(localized: "no_results_for"), trimmed))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MCLRemoteSessionList(
                    hostID: state.selectedComputer?.id ?? "",
                    workspaces: results.workspaces,
                    ungroupedSessions: results.ungroupedSessions,
                    bottomSpacerHeight: 0
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { MCLRemoteSessionStore.shared.activate() }
    }
}

/// [MCL] 远程列表复用本机首页的 List + Section 头部 + 卡片行布局：
/// 分组标题用本机“置顶/本周”同款灰色 footnote 样式，但文案为 DSH 工作区名。
private struct MCLRemoteSessionList: View {
    let hostID: String
    let workspaces: [MCLWorkspaceGroup]
    let ungroupedSessions: [MCLSessionSummary]
    let bottomSpacerHeight: CGFloat
    var syncErrorDetail: String? = nil
    var isOffline: Bool = false
    @State private var openedSession: MCLSessionSummary?

    private var hasSyncError: Bool {
        guard let syncErrorDetail else { return false }
        return !syncErrorDetail.isEmpty
    }

    var body: some View {
        List {
            if let detail = syncErrorDetail, hasSyncError {
                Section {
                    MCLRemoteDiagnosticRow(
                        symbol: "exclamationmark.triangle.fill",
                        symbolColor: .white,
                        symbolBackground: .red,
                        title: String(localized: "mcl_remote_sync_failed_title"),
                        subtitle: detail
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .mclRemoteSessionCardListRow()
                }
            } else if isOffline {
                Section {
                    MCLRemoteDiagnosticRow(
                        symbol: "wifi.slash",
                        symbolColor: .secondary,
                        symbolBackground: Color.gray.opacity(0.2),
                        title: String(localized: "mcl_remote_offline_title"),
                        subtitle: String(localized: "mcl_remote_offline_detail")
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .mclRemoteSessionCardListRow()
                }
            }
            ForEach(workspaces) { workspace in
                Section {
                    if workspace.sessions.isEmpty {
                        workspaceEmptyRow(workspace)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .mclRemoteSessionCardListRow()
                    } else {
                        ForEach(workspace.sessions) { session in
                            Button {
                                openedSession = session
                            } label: {
                                MCLRemoteSessionRow(session: session)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                                .mclRemoteSessionCardListRow()
                        }
                    }
                } header: {
                    MCLRemoteSectionHeader(title: workspace.name)
                }
            }
            if !ungroupedSessions.isEmpty {
                Section {
                    ForEach(ungroupedSessions) { session in
                        Button {
                            openedSession = session
                        } label: {
                            MCLRemoteSessionRow(session: session)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                            .mclRemoteSessionCardListRow()
                    }
                } header: {
                    MCLRemoteSectionHeader(title: String(localized: "mcl_remote_ungrouped"))
                }
            }
            if workspaces.isEmpty && ungroupedSessions.isEmpty
                && !hasSyncError && !isOffline {
                Section {
                    MCLRemoteDiagnosticRow(
                        symbol: "tray",
                        symbolColor: .secondary,
                        symbolBackground: Color.gray.opacity(0.2),
                        title: String(localized: "mcl_remote_empty_sessions"),
                        subtitle: String(localized: "mcl_remote_empty_sessions_subtitle")
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .mclRemoteSessionCardListRow()
                }
            }
            if bottomSpacerHeight > 0 {
                Section {
                    Color.clear
                        .frame(height: bottomSpacerHeight)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .hideTopScrollEdgeEffect()
        .navigationDestination(isPresented: Binding(
            get: { openedSession != nil },
            set: { presented in
                if !presented {
                    if let session = openedSession {
                        MCLRemoteSessionStore.shared.sessionClosed(hostID: hostID, sessionID: session.id)
                    }
                    openedSession = nil
                }
            }
        )) {
            if let session = openedSession {
                MCLRemoteConversationView(hostID: hostID, summary: session)
            }
        }
    }

    private func workspaceEmptyRow(_ workspace: MCLWorkspaceGroup) -> some View {
        let reasons = workspace.hiddenReasons ?? [:]
        let total = workspace.hiddenCount ?? reasons.values.reduce(0, +)
        let title: String
        let subtitle: String
        if total > 0 {
            title = String(
                format: String(localized: "mcl_remote_workspace_hidden_title_format"),
                total
            )
            subtitle = hiddenReasonsDetail(reasons)
        } else {
            title = String(localized: "mcl_remote_workspace_empty")
            subtitle = String(localized: "mcl_remote_workspace_empty_subtitle")
        }
        return MCLRemoteDiagnosticRow(
            symbol: total > 0 ? "line.3.horizontal.decrease.circle.fill" : "folder",
            symbolColor: .secondary,
            symbolBackground: Color.gray.opacity(0.2),
            title: title,
            subtitle: subtitle
        )
    }

    private func hiddenReasonsDetail(_ reasons: [String: Int]) -> String {
        let order = [
            "archived", "forked", "subagent", "side", "rewind",
            "parented", "blank", "forkMetadataUnavailable", "notListed", "otherOrigin",
        ]
        let parts: [String] = order.compactMap { key in
            guard let count = reasons[key], count > 0 else { return nil }
            return "\(reasonLabel(key)) \(count)"
        }
        return parts.isEmpty ? reasonLabel("otherOrigin") : parts.joined(separator: ", ")
    }

    private func reasonLabel(_ key: String) -> String {
        switch key {
        case "archived": return String(localized: "mcl_remote_filter_archived")
        case "forked": return String(localized: "mcl_remote_filter_forked")
        case "subagent": return String(localized: "mcl_remote_filter_subagent")
        case "side": return String(localized: "mcl_remote_filter_side")
        case "rewind": return String(localized: "mcl_remote_filter_rewind")
        case "parented": return String(localized: "mcl_remote_filter_parented")
        case "blank": return String(localized: "mcl_remote_filter_blank")
        case "forkMetadataUnavailable": return String(localized: "mcl_remote_filter_metadata")
        case "notListed": return String(localized: "mcl_remote_filter_not_listed")
        default: return String(localized: "mcl_remote_filter_other_origin")
        }
    }
}

private struct MCLRemoteSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.footnote)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .textCase(nil)
    }
}

/// [MCL] Sync/offline/filter diagnostics use the exact same row geometry as a
/// normal session: 38pt icon circle, title line, subtitle line, and the same
/// card padding/width. Only the sync-failure row uses a red circle with the
/// white triangle/exclamation SF Symbol.
private struct MCLRemoteDiagnosticRow: View {
    let symbol: String
    let symbolColor: Color
    let symbolBackground: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(symbolBackground)
                .frame(width: 38, height: 38)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(symbolColor)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(.body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    Text(subtitle)
                        .font(.system(size: UIFontMetrics.default.scaledValue(for: 14)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .accessibilityElement(children: .combine)
    }
}

private struct MCLRemoteSessionRow: View {
    let session: MCLSessionSummary

    private static let iconPalette: [Color] = [
        Color(hex: "#FA5252")!, Color(hex: "#FD7E14")!, Color(hex: "#FAB005")!,
        Color(hex: "#94D82D")!, Color(hex: "#51CF66")!, Color(hex: "#20C997")!,
        Color(hex: "#22B8CF")!, Color(hex: "#339AF0")!, Color(hex: "#5C7CFA")!,
        Color(hex: "#7950F2")!, Color(hex: "#BE4BDB")!, Color(hex: "#F06595")!,
    ]

    private var accent: Color {
        var hash: UInt64 = 1469598103934665603
        for byte in session.id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return Self.iconPalette[Int(hash % UInt64(Self.iconPalette.count))]
    }

    private var symbol: String {
        if session.needsApproval { return "bell.badge.fill" }
        if session.isRunning { return "waveform" }
        return "bubble.left.fill"
    }

    private var statusText: String {
        if session.needsApproval { return String(localized: "mcl_remote_status_approval") }
        if session.isRunning { return String(localized: "mcl_remote_status_running") }
        return String(localized: "mcl_remote_status_idle")
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(accent.opacity(0.2))
                .frame(width: 38, height: 38)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .overlay {
                    if session.needsApproval || session.isRunning {
                        Circle()
                            .stroke(session.needsApproval ? Color.orange : accent, lineWidth: 2.5)
                            .frame(width: 44, height: 44)
                    }
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(session.title)
                        .font(.body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer()
                    Text(session.relativeTime)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack(spacing: 8) {
                    Text(statusText)
                        .font(.system(size: UIFontMetrics.default.scaledValue(for: 14)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .accessibilityElement(children: .combine)
    }
}

/// [MCL] 与首页 `sessionCardListRow` 同款的材质卡片行（原方法为 HomeView fileprivate）。
private extension View {
    func mclRemoteSessionCardListRow() -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
