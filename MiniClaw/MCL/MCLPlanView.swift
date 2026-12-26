import SwiftUI

/// [MCL] 开发者选项 → MCL 计划。
/// 唯一开启入口；所有 MCL 控制/设置都在这里。v1 默认关闭，关闭时界面保持原样。
struct MCLPlanView: View {
    @AppStorage(MCLFeature.enabledKey) private var enabled = MCLFeature.defaultEnabled

    var body: some View {
        List {
            Section {
                Toggle(String(localized: "mcl_enable_title"), isOn: $enabled)
                Text(String(localized: "mcl_enable_desc"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text(String(localized: "mcl_dev_pairing_pending"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text(String(localized: "mcl_status_title"))
            }
        }
        .scrollContentBackground(.hidden)
        .background(ThemeBackground(slot: .settings))
        .navigationTitle(String(localized: "mcl_plan_title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
