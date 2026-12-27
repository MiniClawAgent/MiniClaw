import SwiftUI

/// [MCL] 类似 AirPods 的从底部弹出的附近电脑配对卡片：
/// 仅在总开关开启且手机没有任何已配对设备时由首页自动弹出；点「连接」直接配对。
struct MCLEasyPairSheet: View {
    let host: MCLDiscoveredHost
    let onCancel: () -> Void
    let onConnected: () -> Void

    @ObservedObject private var connection = MCLConnectionController.shared
    @State private var isPairing = false
    @State private var errorDetail: String?

    var body: some View {
        VStack(spacing: 14) {
            Capsule()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 36, height: 5)
                .padding(.top, 6)

            Image(systemName: "desktopcomputer")
                .font(.system(size: 42, weight: .regular))
                .foregroundStyle(.secondary)

            Text(host.hostName)
                .font(.title3)
                .fontWeight(.semibold)
                .lineLimit(1)

            Text(host.endpoint)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(String(localized: "mcl_easy_pair_hint"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let errorDetail {
                Text(errorDetail)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 12) {
                Button {
                    onCancel()
                } label: {
                    Text(String(localized: "mcl_easy_pair_not_now"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isPairing)

                Button {
                    Task { await connect() }
                } label: {
                    HStack(spacing: 6) {
                        if isPairing { ProgressView() }
                        Text(String(localized: "mcl_easy_pair_connect"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPairing)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .interactiveDismissDisabled(isPairing)
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
    }

    private func connect() async {
        guard !isPairing else { return }
        guard let invitation = host.invitation else {
            errorDetail = String(localized: "mcl_pairing_error_invalid")
            return
        }
        isPairing = true
        errorDetail = nil
        let ok = await connection.pair(invitation: invitation)
        isPairing = false
        if ok {
            onConnected()
        } else {
            errorDetail = connection.statusDetail ?? String(localized: "mcl_pairing_error_network")
        }
    }
}
