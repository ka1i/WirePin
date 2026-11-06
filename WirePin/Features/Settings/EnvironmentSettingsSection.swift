import SwiftUI

struct EnvironmentSettingsSection: View {
    let tools: HomebrewToolsModel
    @State private var refreshID = UUID()
    @State private var copyFeedback: StatusMessage?

    var body: some View {
        SectionCard(title: "运行环境") {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                        .frame(width: 18, height: 20).accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("可信后端助手")
                        Text("未接入").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Text("当前版本未连接助手，无法确认本机的安装或运行状态。")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 28)
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .accessibilityElement(children: .combine)
            Divider()
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 10) {
                        Image(systemName: indicator.icon).foregroundStyle(indicator.color)
                            .frame(width: 18, height: 20).accessibilityHidden(true)
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("WireGuard Tools")
                            Text(indicator.title).font(.caption.weight(.semibold)).foregroundStyle(indicator.color)
                        }
                    }
                    Text(tools.description).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 28)
                        .accessibilityIdentifier("settings.tools.status")
                }
                .accessibilityElement(children: .contain)
                Spacer(minLength: 16)
                Button(tools.isChecking ? "正在检测…" : "重新检测") { refreshID = UUID() }
                    .buttonStyle(.bordered).disabled(tools.isChecking)
                    .controlSize(.large)
                    .buttonBorderShape(.roundedRectangle(radius: 6))
                    .fixedSize()
            }.frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            if tools.needsInstallationGuidance {
                Divider()
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Homebrew 安装命令").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(HomebrewWireGuardTools.installCommand).font(.callout.monospaced()).textSelection(.enabled)
                        if let copyFeedback { Text(copyFeedback.text).foregroundStyle(copyFeedback.tone.color) }
                    }
                    Spacer(minLength: 16)
                    Button("复制安装命令") {
                        NSPasteboard.general.clearContents()
                        copyFeedback = NSPasteboard.general.setString(HomebrewWireGuardTools.installCommand, forType: .string)
                            ? StatusMessage("已复制", tone: .success) : StatusMessage("复制失败", tone: .error)
                    }.buttonStyle(.bordered).controlSize(.large)
                        .buttonBorderShape(.roundedRectangle(radius: 6)).fixedSize()
                }.frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            }
        }
        .task(id: refreshID) { copyFeedback = nil; await tools.refresh() }
    }

    private var indicator: (title: String, icon: String, color: Color) {
        switch tools.state {
        case .unchecked: ("检测中", "clock", .secondary)
        case .checking: ("检测中", "clock", StatusTone.information.color)
        case .observed(.detected): ("已检测到", "checkmark.circle.fill", StatusTone.success.color)
        case .observed(.notDetected): ("未检测到", "exclamationmark.triangle.fill", StatusTone.warning.color)
        case .observed(.incomplete), .observed(.mismatchedWireGuardTools): ("需要处理", "exclamationmark.triangle.fill", StatusTone.warning.color)
        case .observed(.unreadable): ("无法检测", "questionmark.circle", StatusTone.warning.color)
        }
    }
}
