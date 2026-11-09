import SwiftUI
import WirePinCore

struct AdvancedSettingsSection: View {
    let helper: HelperModel
    var configurationBusy = false
    @State private var confirmation: HelperMaintenanceOperation?
    @State private var showingReport = false

    private var busy: Bool { helper.isRunning || configurationBusy }

    var body: some View {
        SectionCard(title: "高级") {
            SettingsControlRow(title: "诊断报告", detail: "检查安装与运行状态，生成诊断报告。", status: {
                maintenanceStatus(for: .inspect)
            }) {
                Button { run(.inspect) } label: { Label("运行诊断", systemImage: "stethoscope").frame(width: 112) }
                    .disabled(busy).accessibilityIdentifier("settings.helper.diagnose")
            }
            Divider()
            SettingsControlRow(title: "安装修复", detail: "使用当前 App 提供的版本安装、更新或修复助手。", status: {
                maintenanceStatus(for: .repair)
            }) {
                action("安装修复", symbol: "wrench.and.screwdriver", operation: .repair)
            }
            Divider()
            SettingsControlRow(title: "重启助手", detail: "重新启动助手，保留当前接口连接。", status: {
                maintenanceStatus(for: .restart)
            }) {
                action("重启助手", symbol: "arrow.clockwise", operation: .restart)
            }
            Divider()
            SettingsControlRow(title: "卸载助手", detail: "断开接口并移除助手，保留已导入配置。", status: {
                maintenanceStatus(for: .uninstall)
            }) {
                action("卸载助手", symbol: "trash", operation: .uninstall, role: .destructive)
            }
        }
        .confirmationDialog(confirmationTitle, isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible, presenting: confirmation) { operation in
            Button(confirmationAction(operation), role: operation == .uninstall ? .destructive : nil) { run(operation) }
            Button("取消", role: .cancel) { confirmation = nil }
        } message: { operation in
            switch operation {
            case .uninstall: Text("当前隧道将断开，助手及其运行工具将移除。配置及显示名称记录会保留。")
            case .restart: Text("仅重新启动可信后端助手，当前隧道、配置和累计连接时长会保留。操作需要 macOS 管理员授权。")
            case .repair: Text("使用当前 App 提供的版本安装、更新或修复助手。已有配置和显示名称记录会保留；更新或修复前需先断开受管接口。操作需要 macOS 管理员授权。")
            case .inspect: Text("读取助手与接口的当前状态。")
            }
        }
        .sheet(isPresented: $showingReport) {
            if let report = helper.diagnosticContent { HelperDiagnosticsSheet(report: report) }
        }
    }

    @ViewBuilder
    private func maintenanceStatus(for operation: HelperMaintenanceOperation) -> some View {
        if helper.state.operation == operation {
            feedback(helper.message, tone: helper.statusTone, isRunning: helper.isRunning,
                     identifier: "settings.helper.maintenanceStatus")
        }
    }

    private func feedback(_ message: String, tone: StatusTone, isRunning: Bool, identifier: String) -> some View {
        HStack(spacing: 6) {
            if isRunning { ProgressView().controlSize(.mini) }
            Text(message)
                .font(.caption)
                .foregroundStyle(tone.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .accessibilityIdentifier(identifier)
        }
        .help(message)
    }

    private func action(_ title: String, symbol: String, operation: HelperMaintenanceOperation, role: ButtonRole? = nil) -> some View {
        Button(role: role) { confirmation = operation } label: { Label(title, systemImage: symbol).frame(width: 112) }
            .disabled(busy).accessibilityIdentifier("settings.helper." + operation.rawValue)
    }

    private var confirmationTitle: String { confirmation.map(confirmationAction) ?? "维护可信后端助手" }
    private func confirmationAction(_ operation: HelperMaintenanceOperation) -> String {
        switch operation {
        case .repair: "安装或修复助手"
        case .restart: "重启助手"
        case .uninstall: "卸载助手"
        case .inspect: "运行诊断"
        }
    }

    private func run(_ operation: HelperMaintenanceOperation) {
        confirmation = nil
        Task {
            await helper.run(operation)
            if operation == .inspect, helper.state == .completed(.inspect) { showingReport = true }
        }
    }
}
