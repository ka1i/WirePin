import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class HelperModel {
    enum State: Equatable {
        case idle
        case running(HelperMaintenanceOperation), verifying(HelperMaintenanceOperation)
        case cancelled(HelperMaintenanceOperation), unconfirmed(HelperMaintenanceOperation)
        case completed(HelperMaintenanceOperation)
        case failed(HelperMaintenanceOperation, HelperMaintenanceOutcome)
        case error(HelperMaintenanceOperation, HelperInstallError)

        var operation: HelperMaintenanceOperation? {
            switch self {
            case .idle: nil
            case .running(let operation), .verifying(let operation),
                 .cancelled(let operation), .unconfirmed(let operation), .completed(let operation),
                 .failed(let operation, _), .error(let operation, _): operation
            }
        }
    }
    private(set) var state: State = .idle
    private(set) var report: HelperDiagnosticReport?
    private(set) var diagnosticContent: HelperDiagnosticContent?
    var diagnosticText: String { diagnosticContent?.text ?? "" }
    let health: HelperHealthModel
    @ObservationIgnored private let perform: @Sendable (HelperMaintenanceOperation) async throws -> HelperMaintenanceReceipt

    init(health: HelperHealthModel = HelperHealthModel(),
         perform: @escaping @Sendable (HelperMaintenanceOperation) async throws -> HelperMaintenanceReceipt = { try await HelperInstaller.shared.maintain($0) }) {
        self.health = health; self.perform = perform
    }

    var isRunning: Bool {
        switch state {
        case .running, .verifying: true
        default: false
        }
    }

    var statusTone: StatusTone {
        switch state {
        case .idle, .cancelled: .neutral
        case .running, .verifying: .information
        // A completed inspection means the report was generated, not that every check passed.
        case .completed: .success
        case .unconfirmed, .failed(_, .busy), .failed(_, .unconfirmed), .failed(_, .rollbackIncomplete),
             .error(_, .busy), .error(_, .invalidResponse), .error(_, .authorizationFailed): .warning
        case .error(_, .authorizationCancelled): .neutral
        case .failed, .error(_, .invalidBundle): .error
        }
    }

    func run(_ operation: HelperMaintenanceOperation) async {
        guard !isRunning else { return }
        state = .running(operation)
        do {
            let receipt = try await perform(operation)
            state = .verifying(operation)
            health.invalidate()
            await health.refresh()
            report = receipt.report
            guard receipt.operation == operation else { state = .unconfirmed(operation); return }
            guard receipt.outcome == .completed else { state = .failed(operation, receipt.outcome); return }
            guard let report else { state = .unconfirmed(operation); return }
            switch operation {
            case .inspect:
                diagnosticContent = HelperDiagnosticContent(report: report, health: health)
            case .repair, .restart:
                guard report.installation == .installed, report.registration == .registered,
                      health.state == .responding else { state = .unconfirmed(operation); return }
            case .uninstall:
                guard report.installation == .absent, report.registration == .absent,
                      health.state != .responding else { state = .unconfirmed(operation); return }
            }
            state = .completed(operation)
        } catch let error as HelperInstallError {
            state = error == .authorizationCancelled ? .cancelled(operation) : .error(operation, error)
            // Execution may have committed before a transport/authorization error was returned.
            if error != .authorizationCancelled { health.invalidate(); await health.refresh() }
        } catch is CancellationError { state = .cancelled(operation) }
        catch { state = .unconfirmed(operation); health.invalidate(); await health.refresh() }
    }

    var message: String {
        switch state {
        case .idle: "诊断和维护需要 macOS 管理员授权，配置及显示名称记录会保留。"
        case .running(.inspect): "等待管理员授权并读取诊断信息…"
        case .running(.repair): "等待管理员授权并安装或修复助手…"
        case .running: "等待管理员授权并执行维护…"
        case .verifying: "正在重新检查助手身份和运行状态…"
        case .completed(.inspect): "诊断已完成。"
        case .completed(.repair): "助手已就绪，身份验证和健康检查通过。"
        case .completed(.restart): "助手已重新启动，健康检查通过。"
        case .completed(.uninstall): "助手已卸载，配置及显示名称记录已保留。"
        case .cancelled: "已取消操作。"
        case .unconfirmed: "操作结果尚未确认，请运行诊断检查实际状态。"
        case .failed(_, .busy), .error(_, .busy): "请先断开受管接口，并等待其他操作完成后重试。"
        case .failed(_, .rejected): "维护校验未通过，请运行诊断检查安装。"
        case .failed(_, .rollbackIncomplete): "安装或修复未完成，恢复结果尚未确认，请运行诊断。"
        case .failed: "维护未完成，请运行诊断检查实际状态。"
        case .error(_, .invalidBundle): "App 或内置助手的签名与构建信息无效，无法维护。"
        case .error: "未收到有效维护结果，请运行诊断检查实际状态。"
        }
    }
}
