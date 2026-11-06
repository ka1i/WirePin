import SwiftUI

struct AdvancedSettingsSection: View {
    let installation: HelperModel
    @State private var expanded = false

    var body: some View {
        SectionCard(title: "高级", footer: "支持首次安装可信后端助手；诊断、更新与修复、重启和卸载尚未接入。") {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsControlRow(title: "诊断报告", detail: "检查可信后端助手、Mach 服务、运行环境和脱敏服务日志。") {
                        action("运行诊断", symbol: "stethoscope")
                    }
                    Divider()
                    SettingsControlRow(title: "安装助手", detail: "首次安装用于管理本机 WireGuard 接口的特权服务。") {
                        Button {
                            Task { await installation.install() }
                        } label: {
                            Label(installation.isInstalling ? "正在安装…" : "安装助手", systemImage: "arrow.down.circle")
                                .frame(width: 112)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!installation.canInstall)
                        .accessibilityIdentifier("settings.helper.install")
                    }
                    HStack(spacing: 8) {
                        if installation.isInstalling { ProgressView().controlSize(.small) }
                        Text(installation.message).font(.caption).foregroundStyle(installation.statusTone.color)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings.helper.installStatus")
                    }.padding(.bottom, 10)
                    Divider()
                    SettingsControlRow(title: "重启助手", detail: "重新启动可信后端助手；不会修改配置、累计时长或当前 WireGuard 接口。") {
                        action("重启助手…", symbol: "arrow.clockwise")
                    }
                    Divider()
                    SettingsControlRow(title: "卸载助手", detail: "停止接口并卸载特权服务；配置与历史记录会保留。") {
                        action("卸载助手…", symbol: "trash", role: .destructive)
                    }
                }.padding(.top, 4)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("故障排除")
                    Text("可安装可信后端助手，或查看后续维护项目。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { expanded.toggle() }
            }
        }
    }

    private func action(_ title: String, symbol: String, role: ButtonRole? = nil) -> some View {
        Button(role: role) {} label: { Label(title, systemImage: symbol).frame(width: 112) }
            .disabled(true)
    }
}
