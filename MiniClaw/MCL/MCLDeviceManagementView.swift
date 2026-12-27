import SwiftUI

/// [MCL] 远程首页右上菜单 → 设备管理：查看本机已配对电脑并忽略配对。
/// 忽略配对只删除本机 Keychain/缓存/runtime，不撤销 DSH Host 端设备白名单。
struct MCLDeviceManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var connection = MCLConnectionController.shared
    @ObservedObject private var state = MCLRuntimeState.shared
    @State private var pendingIgnoreHostID: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if connection.pairedDevices.isEmpty {
                        Text(String(localized: "mcl_paired_devices_empty"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(connection.pairedDevices) { device in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(device.hostName)
                                        if state.selectedComputerID == device.hostID {
                                            Text(String(localized: "mcl_paired_devices_current"))
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.12))
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(device.hostID)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                    if let endpoint = device.endpoint {
                                        Text(endpoint)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.7)
                                    }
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
                } footer: {
                    Text(String(localized: "mcl_pairing_ignore_message"))
                }
            }
            .scrollContentBackground(.hidden)
            .background(ThemeBackground(slot: .settings))
            .navigationTitle(Text(String(localized: "mcl_remote_device_management")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "cancel")) { dismiss() }
                }
            }
            .task {
                connection.refreshPairedDevices()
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
    }
}
