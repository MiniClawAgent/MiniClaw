import SwiftUI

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

/// [MCL] 远程首页顶部中轴：上标题 = 设备名称，下标题 = 从 DSH 拉取到的模型名称。
/// 无双击/展开动作，不画 chevron；视觉沿用 AppHeaderTitlePills 的两层 ChatGlass 胶囊。
struct MCLRemoteHeaderPills: View {
    let deviceName: String
    let modelName: String

    var body: some View {
        VStack(spacing: 2) {
            pill(deviceName,
                 font: .system(size: 13, weight: .semibold),
                 horizontalPadding: 10, verticalPadding: 4)
            pill(modelName,
                 font: .system(size: 10, weight: .medium),
                 horizontalPadding: 8, verticalPadding: 2.5)
        }
        .transaction { $0.animation = nil }
    }

    private func pill(_ title: String, font: Font,
                      horizontalPadding: CGFloat, verticalPadding: CGFloat) -> some View {
        ChatGlass.apply(
            Text(title)
                .font(font)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding),
            cornerRadius: 14
        )
        .accessibilityLabel(title)
    }
}

/// [MCL] 远程首页：工作区会话列表 = 当前电脑最近一次快照（在线或离线缓存）。
struct MCLRemoteHomeView: View {
    @ObservedObject private var state = MCLRuntimeState.shared

    var body: some View {
        Group {
            if state.selectedComputer != nil {
                workspaceList
            } else {
                unconnectedView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workspaceList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(String(localized: "mcl_remote_workspaces_title"))
                        .font(.headline)
                    Spacer(minLength: 8)
                    if state.selectedComputer?.isOnline == false {
                        Label(String(localized: "mcl_remote_offline_cache"), systemImage: "wifi.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                if state.workspaces.isEmpty && state.ungroupedSessions.isEmpty {
                    Text(String(localized: "mcl_remote_empty_sessions"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 48)
                } else {
                    ForEach(state.workspaces) { workspace in
                        MCLRemoteWorkspaceSection(workspace: workspace)
                    }
                    if !state.ungroupedSessions.isEmpty {
                        MCLRemoteWorkspaceSection(workspace: MCLWorkspaceGroup(
                            id: "mcl-ungrouped",
                            name: String(localized: "mcl_remote_ungrouped"),
                            sessions: state.ungroupedSessions
                        ))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 120)
        }
        .scrollDismissesKeyboard(.interactively)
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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results.workspaces) { workspace in
                            MCLRemoteWorkspaceSection(workspace: workspace)
                        }
                        if !results.ungroupedSessions.isEmpty {
                            MCLRemoteWorkspaceSection(workspace: MCLWorkspaceGroup(
                                id: "mcl-ungrouped",
                                name: String(localized: "mcl_remote_ungrouped"),
                                sessions: results.ungroupedSessions
                            ))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 120)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MCLRemoteWorkspaceSection: View {
    let workspace: MCLWorkspaceGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(workspace.name)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.top, 18)
            .padding(.bottom, 6)

            ForEach(workspace.sessions) { session in
                MCLRemoteSessionRow(session: session)
                    .padding(.leading, 28)
            }
        }
    }
}

private struct MCLRemoteSessionRow: View {
    let session: MCLSessionSummary

    var body: some View {
        HStack(spacing: 8) {
            if session.isRunning || session.needsApproval {
                Circle()
                    .fill(session.needsApproval ? Color.orange : Color.green)
                    .frame(width: 6, height: 6)
            }
            Text(session.title)
                .font(.system(size: 15))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(session.relativeTime)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(minHeight: 42)
        .accessibilityElement(children: .combine)
    }
}
