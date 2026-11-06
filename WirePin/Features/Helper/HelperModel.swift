import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class HelperModel {
    enum State: Equatable {
        case idle, installing, verifying, installed, cancelled, unconfirmed
        case failed(FirstInstallOutcome)
        case error(HelperInstallError)
    }
    private(set) var state: State = .idle
    let health: HelperHealthModel
    @ObservationIgnored private let perform: @Sendable () async throws -> FirstInstallReceipt

    init(health: HelperHealthModel, perform: @escaping @Sendable () async throws -> FirstInstallReceipt) {
        self.health = health
        self.perform = perform
    }

    convenience init() {
        self.init(health: HelperHealthModel()) { try await HelperInstaller.shared.install() }
    }

    var isInstalling: Bool { state == .installing || state == .verifying }
    var canInstall: Bool { !isInstalling && health.state != .checking && health.state != .responding }

    var statusTone: StatusTone {
        switch state {
        case .idle, .cancelled: .neutral
        case .installing, .verifying: .information
        case .installed: .success
        case .unconfirmed, .failed(.occupied), .failed(.rollbackIncomplete),
             .error(.busy), .error(.invalidResponse), .error(.authorizationFailed): .warning
        case .error(.authorizationCancelled): .neutral
        case .failed, .error(.invalidBundle): .error
        }
    }

    func install() async {
        guard !isInstalling else { return }
        state = .installing
        do {
            let receipt = try await perform()
            state = .verifying
            health.invalidate()
            await health.refresh()
            guard receipt.outcome == .installed else { state = .failed(receipt.outcome); return }
            state = health.state == .responding ? .installed : .unconfirmed
        } catch is CancellationError {
            state = .cancelled
        } catch let error as HelperInstallError {
            state = error == .authorizationCancelled ? .cancelled : .error(error)
            if error != .authorizationCancelled { health.invalidate(); await health.refresh() }
        } catch {
            state = .error(.authorizationFailed)
            health.invalidate(); await health.refresh()
        }
    }

    var message: String {
        switch state {
        case .idle: "首次安装需要 macOS 管理员授权。WirePin 不收集密码。"
        case .installing: "等待 macOS 管理员授权并安装助手…请在系统认证窗口中完成授权。"
        case .verifying: "安装已执行，正在验证助手身份和响应…"
        case .installed: "助手安装完成，身份验证和健康检查已通过。"
        case .cancelled: "已取消安装。"
        case .unconfirmed: "安装已执行，但尚未确认助手可用。请重新检测运行状态。"
        case .failed(.occupied): "检测到已有安装或残留，未覆盖任何已有文件。更新与修复尚未接入。"
        case .failed(.rejected): "安装校验未通过，操作已拒绝。"
        case .failed(.rollbackIncomplete): "安装未完成，清理结果尚未确认。请保留现有文件以便检查。"
        case .failed: "安装失败，未完成服务注册。"
        case .error(.invalidBundle): "App 或内置助手的签名与构建信息无效，无法安装。"
        case .error(.busy): "已有安装操作正在进行，请等待完成。"
        case .error(.invalidResponse): "未收到有效安装结果，安装状态尚未确认。请重新检测。"
        case .error: "系统授权或安装执行未完成，安装状态尚未确认。"
        }
    }
}
