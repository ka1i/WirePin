import Foundation
import Observation
import ServiceManagement

@MainActor protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor @Observable final class LoginItemSettings {
    private let service: any LoginItemService
    private(set) var status: SMAppService.Status
    private(set) var feedback: StatusMessage?
    var errorMessage: String? { feedback?.text }

    init(service: any LoginItemService = SMAppService.mainApp) {
        self.service = service
        status = service.status
    }

    var requested: Bool { status == .enabled || status == .requiresApproval }

    func refresh() { status = service.status }

    func setRequested(_ enabled: Bool) {
        refresh()
        feedback = nil
        guard requested != enabled else { return }
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {
            feedback = StatusMessage("无法更新登录项：\(error.localizedDescription)", tone: .error)
        }
        refresh()
        if requested != enabled, errorMessage == nil {
            feedback = StatusMessage("登录项状态未更新，请检查系统设置。", tone: .warning)
        }
    }
}
