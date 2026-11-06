import Foundation
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct MenuBarPresentationTests {
    @Test(arguments: [HelperHealthClientError.timedOut, .connectionInvalidated, .peerRejected, .invalidReply])
    func failedHealthCheckDoesNotInventMissingInstallation(_ error: HelperHealthClientError) {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .failed(error), installation: .unknown))
        guard case .notice(let notice) = presentation.content else {
            Issue.record("A failed health check must present one warning")
            return
        }
        #expect(!notice.title.contains("未安装"))
        #expect(notice.detail != nil)
    }

    @Test func missingInstallationNeedsFilesystemEvidence() {
        let missing = MenuBarPresentation(helperStatus: .init(health: .failed(.connectionInvalidated), installation: .missing))
        guard case .notice(let notice) = missing.content else {
            Issue.record("A missing installation must explain how to proceed")
            return
        }
        #expect(notice.title.contains("未安装"))

        let responding = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .missing))
        #expect(responding.content == .ready)
    }
}
