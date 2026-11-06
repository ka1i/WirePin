import Foundation
import ServiceManagement
import Testing
@testable import WirePin

@MainActor
struct LoginItemSettingsTests {
    @Test func enabledStateFollowsSystemIncludingExternalChanges() {
        let backend = TestLoginItem()
        let settings = LoginItemSettings(service: backend)
        #expect(!settings.requested)
        settings.setRequested(true)
        #expect(settings.status == .enabled)
        settings.setRequested(false)
        #expect(settings.status == .notRegistered)
        backend.status = .enabled
        settings.refresh()
        #expect(settings.requested)
    }

    @Test func pendingRegistrationCanBeCancelled() {
        let backend = TestLoginItem()
        backend.result = .requiresApproval
        let settings = LoginItemSettings(service: backend)
        settings.setRequested(true)
        #expect(settings.requested)
        #expect(settings.status == .requiresApproval)
        settings.setRequested(false)
        #expect(!settings.requested)
    }

    @Test func failureLeavesSystemStateIntact() {
        let backend = TestLoginItem()
        backend.fails = true
        let settings = LoginItemSettings(service: backend)
        settings.setRequested(true)
        #expect(!settings.requested)
        #expect(settings.errorMessage != nil)
        backend.fails = false
        settings.setRequested(true)
        #expect(settings.errorMessage == nil)
        backend.fails = true
        settings.setRequested(false)
        #expect(settings.requested)
        #expect(settings.errorMessage != nil)
    }
}

@MainActor private final class TestLoginItem: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var result: SMAppService.Status = .enabled
    var fails = false

    func register() throws {
        if fails { throw CocoaError(.fileWriteNoPermission) }
        status = result
    }

    func unregister() throws {
        if fails { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
}
