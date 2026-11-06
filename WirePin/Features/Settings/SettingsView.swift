import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @State private var tools = HomebrewToolsModel()
    @State private var helper = HelperModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var loginItem = LoginItemSettings()
    @AppStorage(MenuAppearancePreference.focusRingKey) private var showsKeyboardFocusRing = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 32) {
                SectionCard(title: "通用") {
                    setting("启动时自动运行", detail: "仅启动菜单栏 App，不安装可信后端助手，也不自动连接接口。",
                            isOn: Binding(get: { loginItem.requested }, set: loginItem.setRequested),
                            identifier: "settings.launchAtLogin")
                    if loginItem.status == .requiresApproval {
                        Text("等待批准，请在系统设置中允许 WirePin 登录时启动。")
                            .foregroundStyle(StatusTone.warning.color)
                        Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    if let feedback = loginItem.feedback {
                        Text(feedback.text).foregroundStyle(feedback.tone.color)
                    }
                    Divider()
                    setting("显示菜单键盘焦点环", detail: "仅影响菜单栏窗口；主窗口始终保留系统键盘焦点提示。",
                            isOn: $showsKeyboardFocusRing, identifier: "settings.menuFocusRing")
                }
                SectionCard(title: "配置") {
                    SettingsControlRow(title: "WireGuard 配置", detail: "配置导入尚未接入助手，暂时无法写入 /etc/wireguard。") {
                        Button("导入配置…") {}.disabled(true)
                    }
                }
                EnvironmentSettingsSection(tools: tools, helper: helper.health)
                AdvancedSettingsSection(installation: helper)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onAppear { loginItem.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { loginItem.refresh() }
        }
    }

    private func setting(_ title: String, detail: String, isOn: Binding<Bool>, identifier: String) -> some View {
        SettingsControlRow(title: title, detail: detail) {
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
                .accessibilityHint(detail).accessibilityIdentifier(identifier)
        }
    }
}
