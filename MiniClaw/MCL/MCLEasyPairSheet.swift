import SwiftUI
import UIKit

/// [MCL] 类似 AirPods 的全局附近电脑配对卡片（由根层覆盖窗口呈现）：
/// 总开关开启且手机没有已配对设备时弹出；点「连接」直接配对，点右上角关闭或向下拉动只收起当前广播。
struct MCLEasyPairSheet: View {
    let host: MCLDiscoveredHost
    let onCancel: () -> Void
    let onConnected: () -> Void

    @ObservedObject private var connection = MCLConnectionController.shared
    @State private var isPairing = false
    @State private var errorDetail: String?
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                    Text(host.displayHarnessName)
                        .font(.system(size: 26, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 52)
                        .accessibilityAddTraits(.isHeader)

                    if let computerName = host.displayComputerName {
                        Text(computerName)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.86))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 52)
                            .padding(.top, 4)
                    }

                    Image(systemName: host.iconSymbol)
                        .font(.system(size: 104, weight: .regular))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.primary)
                        .frame(height: 110)
                        .padding(.top, 10)
                        .accessibilityHidden(true)

                    Text(host.endpoint)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                        .accessibilityLabel(Text(host.endpoint))

                    if let errorDetail {
                        Text(errorDetail)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 26)

                Button {
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.primary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(isPairing)
                .padding(.top, 16)
                .padding(.trailing, 16)
                .accessibilityLabel(Text(String(localized: "mcl_easy_pair_close")))
            }

            Spacer(minLength: 12)

            Button {
                Task { await connect() }
            } label: {
                HStack(spacing: 6) {
                    if isPairing { ProgressView() }
                    Text(String(localized: "mcl_easy_pair_connect"))
                        .font(.system(size: 18, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isPairing)
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
        .frame(height: 380)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 44, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 44, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
        .offset(y: max(0, dragOffset))
        .gesture(dragToDismiss)
        .accessibilityAddTraits(.isModal)
    }

    /// 下拉与右上角关闭等价：只收起当前这个配对请求。
    private var dragToDismiss: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .onChanged { value in
                guard !isPairing, value.translation.height > 0 else { return }
                dragOffset = value.translation.height
            }
            .onEnded { value in
                guard !isPairing else {
                    dragOffset = 0
                    return
                }
                if value.translation.height > 90 || value.predictedEndTranslation.height > 160 {
                    onCancel()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        dragOffset = 0
                    }
                }
            }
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
