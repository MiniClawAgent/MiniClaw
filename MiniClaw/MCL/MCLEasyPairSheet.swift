import SwiftUI

/// [MCL] 类似 AirPods 的全局附近电脑配对卡片（由根层覆盖窗口呈现）：
/// 总开关开启且手机没有已配对设备时弹出；点「连接」直接配对，点右上角关闭或向下拉动即忽略本次请求。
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
                VStack(spacing: 10) {
                    Text(host.hostName)
                        .font(.system(size: 25, weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.72)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 46)
                        .accessibilityAddTraits(.isHeader)

                    Image(systemName: host.iconSymbol)
                        .font(.system(size: 78, weight: .regular))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.primary)
                        .frame(height: 88)
                        .padding(.top, 2)
                        .accessibilityHidden(true)

                    Text(host.endpoint)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, 8)
                        .accessibilityLabel(Text(host.endpoint))

                    if let errorDetail {
                        Text(errorDetail)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 12)
                    }
                }
                .frame(maxWidth: .infinity)

                Button {
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.primary.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .disabled(isPairing)
                .padding(.top, 14)
                .padding(.trailing, 14)
                .accessibilityLabel(Text(String(localized: "mcl_easy_pair_close")))
            }

            Spacer(minLength: 12)

            Button {
                Task { await connect() }
            } label: {
                HStack(spacing: 6) {
                    if isPairing { ProgressView() }
                    Text(String(localized: "mcl_easy_pair_connect"))
                        .font(.system(size: 17, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isPairing)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(height: 350)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.28), radius: 26, y: 10)
        .offset(y: max(0, dragOffset))
        .gesture(dragToDismiss)
        .accessibilityAddTraits(.isModal)
    }

    /// 下拉与右上角关闭等价：忽略该 Host 的本次配对请求（10 分钟内不再弹）。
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
