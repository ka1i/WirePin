import SwiftUI
import WirePinCore

struct EnvironmentSettingsSection: View {
    let tools: HomebrewToolsModel
    let helper: HelperHealthModel
    @State private var refreshID = UUID()
    @State private var copyFeedback: StatusMessage?

    var body: some View {
        SectionCard(title: "运行环境") {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 10) {
                        Image(systemName: helperStatus == .responding ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(helperStatus.tone.color)
                            .frame(width: 18, height: 20).accessibilityHidden(true)
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("可信后端助手")
                            Text(helperStatus.label).font(.caption.weight(.semibold)).foregroundStyle(helperStatus.tone.color)
                        }
                    }
                    Text(helperDescription)
                        .font(.caption)
                        .foregroundStyle(helper.displayState == .responding && helper.runtimeVersions == nil
                                         ? StatusTone.warning.color : .secondary)
                        .padding(.leading, 28)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.helper.status")
                }
                .accessibilityElement(children: .contain)
                Spacer(minLength: 16)
                Button(helper.showsCheckProgress ? "正在检测…" : "重新检测") {
                    Task { await helper.recheck() }
                }
                .buttonStyle(.bordered).disabled(helper.showsCheckProgress)
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle(radius: 6))
                .fixedSize()
                .accessibilityIdentifier("settings.helper.refresh")
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .accessibilityElement(children: .contain)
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
                    .accessibilityIdentifier("settings.tools.refresh")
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

    private var helperStatus: HelperServiceStatus { helper.serviceStatus }

    private var helperDescription: String {
        guard helper.displayState == .responding else { return helper.description }
        guard let versions = helper.runtimeVersions else {
            return "助手运行依赖不可用，请使用安装修复。"
        }
        return "助手身份验证通过 · wg \(versions.wireGuardTools) · wireguard-go \(versions.wireguardGo)"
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
