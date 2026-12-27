import SwiftUI

/// [MCL] 开发者选项 → MCL 计划。
/// 唯一开启入口；所有 MCL 控制/设置都在这里。v1 默认关闭，关闭时界面保持原样。
struct MCLPlanView: View {
    @AppStorage(MCLFeature.enabledKey) private var enabled = MCLFeature.defaultEnabled
    @ObservedObject private var connection = MCLConnectionController.shared
    @ObservedObject private var discovery = MCLDiscovery.shared
    @State private var invitationText = ""
    @State private var showScanner = false
    @State private var pendingIgnoreHostID: String?

    var body: some View {
        List {
            Section {
                Toggle(String(localized: "mcl_enable_title"), isOn: $enabled)
                Text(String(localized: "mcl_enable_desc"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if enabled {
                Section {
                    TextField(String(localized: "mcl_pairing_invite_placeholder"),
                              text: $invitationText, axis: .vertical)
                        .lineLimit(2...6)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()

                    Button {
                        showScanner = true
                    } label: {
                        Label(String(localized: "mcl_scan_button"), systemImage: "qrcode.viewfinder")
                    }

                    Button {
                        Task {
                            let paired = await connection.pair(invitationText: invitationText)
                            if paired { invitationText = "" }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if connection.phase == .pairing { ProgressView() }
                            Text(String(localized: "mcl_pairing_connect"))
                        }
                    }
                    .disabled(invitationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || connection.isBusy)

                    connectionStatus

                    if connection.hasActiveRecord {
                        HStack(spacing: 16) {
                            Button {
                                Task { await connection.refresh() }
                            } label: {
                                Label(String(localized: "mcl_pairing_refresh"),
                                      systemImage: "arrow.clockwise")
                            }
                            .disabled(connection.isBusy)

                            Button(role: .destructive) {
                                connection.disconnect()
                            } label: {
                                Label(String(localized: "mcl_pairing_disconnect"),
                                      systemImage: "wifi.slash")
                            }
                            .disabled(connection.isBusy)
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text(String(localized: "mcl_pairing_section"))
                } footer: {
                    Text(String(localized: "mcl_pairing_hint"))
                }

                Section {
                    if discovery.isBrowsing && discovery.hosts.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(String(localized: "mcl_discovery_searching"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else if discovery.lastError != nil && discovery.hosts.isEmpty {
                        Text(String(localized: "mcl_discovery_unavailable"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if discovery.hosts.isEmpty {
                        Text(String(localized: "mcl_discovery_empty"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(discovery.hosts) { host in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Image(systemName: "desktopcomputer")
                                        .foregroundStyle(.secondary)
                                    Text(host.hostName)
                                }
                                Text(host.endpoint)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                            .padding(.vertical, 2)
                            .accessibilityElement(children: .combine)
                        }
                    }
                } header: {
                    Text(String(localized: "mcl_discovery_section"))
                } footer: {
                    Text(String(localized: "mcl_discovery_hint"))
                }

                Section {
                    if connection.pairedDevices.isEmpty {
                        Text(String(localized: "mcl_paired_devices_empty"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(connection.pairedDevices) { device in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.hostName)
                                    Text(device.hostID)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                                Spacer(minLength: 8)
                                Button(role: .destructive) {
                                    pendingIgnoreHostID = device.hostID
                                } label: {
                                    Text(String(localized: "mcl_pairing_ignore"))
                                }
                                .buttonStyle(.borderless)
                                .disabled(connection.isBusy)
                            }
                        }
                    }
                } header: {
                    Text(String(localized: "mcl_paired_devices_section"))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ThemeBackground(slot: .settings))
        .navigationTitle(String(localized: "mcl_plan_title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if enabled {
                connection.restoreCachedComputers()
                connection.reconnectIfOffline()
                connection.refreshPairedDevices()
                discovery.start()
            }
        }
        .onChange(of: enabled) { isOn in
            if isOn {
                connection.restoreCachedComputers()
                connection.reconnectIfOffline()
                connection.refreshPairedDevices()
                discovery.start()
            } else {
                connection.disconnect()
                discovery.stop()
            }
        }
        .onDisappear {
            discovery.stop()
        }
        .sheet(isPresented: $showScanner) {
            MCLQRScannerSheet { code in
                invitationText = code
                Task {
                    let paired = await connection.pair(invitationText: code)
                    if paired { invitationText = "" }
                }
            }
        }
        .alert(Text(String(localized: "mcl_pairing_ignore_title")),
               isPresented: Binding(get: { pendingIgnoreHostID != nil },
                                    set: { if !$0 { pendingIgnoreHostID = nil } })) {
            Button(String(localized: "mcl_pairing_ignore"), role: .destructive) {
                if let hostID = pendingIgnoreHostID {
                    connection.ignorePairing(hostID: hostID)
                }
                pendingIgnoreHostID = nil
            }
            Button(String(localized: "cancel"), role: .cancel) {
                pendingIgnoreHostID = nil
            }
        } message: {
            Text(String(localized: "mcl_pairing_ignore_message"))
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        HStack(spacing: 8) {
            if connection.isBusy { ProgressView() }
            Text(statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let detail = connection.statusDetail {
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch connection.phase {
        case .idle:
            return String(localized: "mcl_pairing_status_idle")
        case .pairing:
            return String(localized: "mcl_pairing_status_pairing")
        case .refreshing:
            return String(localized: "mcl_pairing_status_refreshing")
        case .connected:
            return String(localized: "mcl_pairing_status_connected")
        case .reconnecting:
            return String(localized: "mcl_pairing_status_reconnecting")
        case .offline:
            return String(localized: "mcl_pairing_status_offline")
        case .failed:
            return String(localized: "mcl_pairing_status_failed")
        }
    }
}
