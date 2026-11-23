import SwiftUI
import WirePinCore

/// Optional sidebar row for configurations that could not produce a public summary.
struct UnavailableConfigurationRow: View {
    let configuration: UnavailableConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(configuration.repairReference?.displayName.value ?? configuration.fileName)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(configuration.failure == .invalidConfiguration ? StatusTone.error.color : StatusTone.warning.color)
            }
            Text(configuration.failure == .invalidConfiguration ? "配置内容或接口名称无效" : "无法安全读取配置文件")
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
