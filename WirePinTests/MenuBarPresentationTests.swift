import Foundation
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct MenuBarPresentationTests {
    @Test(arguments: [HelperClientError.timedOut, .connectionInvalidated, .peerRejected, .invalidReply])
    func failedHealthCheckDoesNotInventMissingInstallation(_ error: HelperClientError) {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .failed(error), installation: .unknown),
            listState: .unavailable, configurationCount: 0)
        guard case .notice(let notice) = presentation.content else {
            Issue.record("A failed health check must present one warning")
            return
        }
        #expect(!notice.title.contains("未安装"))
        #expect(notice.detail != nil)
    }

    @Test func missingInstallationNeedsFilesystemEvidence() {
        let missing = MenuBarPresentation(helperStatus: .init(health: .failed(.connectionInvalidated), installation: .missing),
            listState: .unavailable, configurationCount: 0)
        guard case .notice(let notice) = missing.content else {
            Issue.record("A missing installation must explain how to proceed")
            return
        }
        #expect(notice.title.contains("未安装"))

        let responding = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .missing),
            listState: .loaded, configurationCount: 0)
        #expect(responding.content == .empty)
    }

    @Test func recoveryRemovesWarningWithoutKeepingOldText() {
        let failed = MenuBarPresentation(helperStatus: .init(health: .failed(.timedOut), installation: .present),
            listState: .loaded, configurationCount: 1)
        guard case .notice = failed.content else { Issue.record("Expected a warning"); return }
        let recovered = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 1)
        #expect(recovered.content == .interfaces(nil))
    }

    @Test func loadingAndEmptyConfigurationsAreNotErrors() {
        let checking = MenuBarPresentation(helperStatus: .init(health: .checking, installation: .unknown),
            listState: .idle, configurationCount: 0)
        #expect(checking.content == .checking)
        let loading = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loading, configurationCount: 0)
        #expect(loading.content == .loadingConfigurations)
        let empty = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 0)
        #expect(empty.content == .empty)
    }

    @Test func listFailureIsNotAnEmptyConfigurationDirectory() {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .unavailable, configurationCount: 0, listError: "读取配置失败。")
        guard case .notice(let notice) = presentation.content else {
            Issue.record("A failed read must not claim the directory is empty")
            return
        }
        #expect(notice.detail == "读取配置失败。")
    }
}
