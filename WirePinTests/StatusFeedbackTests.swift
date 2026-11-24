import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct StatusFeedbackTests {
    @Test func installReceiptDoesNotLookSuccessfulUntilHealthIsVerified() async {
        let health = HelperHealthModel { throw HelperClientError.timedOut }
        let installation = HelperModel(health: health) { operation in
            HelperMaintenanceReceipt(requestID: UUID(), operation: operation, outcome: .completed,
                report: HelperDiagnosticReport(installation: .installed, registration: .registered))
        }
        await installation.run(.repair)
        #expect(installation.statusTone == .warning)
        #expect(health.statusTone == .warning)
    }

    @Test func rejectedIdentityIsDifferentFromAnUnreachableHelper() async {
        let health = HelperHealthModel { throw HelperClientError.peerRejected }
        await health.refresh()
        #expect(health.statusTone == .error)
        #expect(StatusTone.tunnel(for: .unknown, observation: .pending, health: health.displayState) == .warning)
    }

    @Test func cancelledInstallationIsNeutral() async {
        let health = HelperHealthModel { throw HelperClientError.timedOut }
        let installation = HelperModel(health: health) { _ in throw HelperInstallError.authorizationCancelled }
        await installation.run(.repair)
        #expect(installation.statusTone == .neutral)
    }

    @Test func aRejectedInstallAndAnOccupiedDestinationHaveDifferentFeedback() async {
        for (outcome, tone) in [(HelperMaintenanceOutcome.rejected, StatusTone.error), (.busy, .warning)] {
            let health = HelperHealthModel { throw HelperClientError.timedOut }
            let installation = HelperModel(health: health) { operation in
                HelperMaintenanceReceipt(requestID: UUID(), operation: operation, outcome: outcome)
            }
            await installation.run(.repair)
            #expect(installation.statusTone == tone)
        }
    }

    @Test func aLostClearReplyRemainsUnconfirmedWhileRejectionIsAnError() async throws {
        let domain = "WirePin.status-feedback." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        for (error, tone) in [(HelperClientError.timedOut, StatusTone.warning), (.invalidReply, .warning), (.peerRejected, .error)] {
            let logs = LogModel(defaults: defaults) { _ in throw error }
            #expect(await logs.clear() == .unconfirmed)
            #expect(logs.failure?.tone == tone)
        }
    }

    @Test func anUnknownSnapshotWithFailureTextStaysUnconfirmed() async {
        let model = ApplicationModel(perform: { _ in
            TunnelSnapshot(state: .unknown, failure: "运行记录未能保存，请重新检测。")
        }, sample: { nil })
        await model.refresh()
        #expect(model.feedback?.tone == .warning)
        let menu = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 0, feedback: model.feedback)
        guard case .notice(let notice) = menu.content else {
            Issue.record("An unconfirmed runtime result must remain visible")
            return
        }
        #expect(notice.tone == .warning)
    }

    @Test func invalidRenameReplyDoesNotClaimThatTheWriteFailed() async throws {
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) },
            list: { ConfigurationList(configurations: [record]) },
            importConfiguration: { _, _, _ in record }, rename: { _, _, _ in throw HelperClientError.invalidReply })
        #expect(await model.rename(record, to: "Office") == false)
        #expect(model.actionFeedback[record.id]?.tone == .warning)
    }

    @Test func savedImportStaysAWarningUntilItAppearsInTheList() async throws {
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let readable = Mutex(false)
        let model = ConfigurationWorkspaceModel(readFile: { _ in
            ConfigurationImportFile(source: source, suggestedName: "wg0")
        }, list: {
            guard readable.withLock({ $0 }) else { throw HelperClientError.timedOut }
            return ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in record })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.importFeedback?.tone == .warning)
        readable.withLock { $0 = true }
        await model.refresh()
        #expect(model.importFeedback?.tone == .success)
    }

    @Test func lostSaveReplyChangesToSuccessOnlyAfterReadingTheSavedBytes() async throws {
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let disk = Mutex(source)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let editor = ConfigurationEditorModel(configuration: record, readSource: { name in
            try ConfigurationSource(interfaceName: name, source: disk.withLock { $0 })
        }, save: { _, bytes, _ in
            disk.withLock { $0 = bytes }
            throw HelperClientError.timedOut
        })
        await editor.loadIfNeeded()
        editor.draft += "\n# saved\n"
        #expect(await editor.save() == false)
        #expect(editor.feedback?.tone == .warning)
        await editor.verifySave()
        #expect(editor.feedback?.tone == .success)
    }

    @Test func invalidDraftIsAnErrorWithoutSubmittingIt() async throws {
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let editor = ConfigurationEditorModel(configuration: record, readSource: { name in
            try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in
            Issue.record("Invalid draft must not be submitted")
            throw HelperClientError.transportFailure
        })
        await editor.loadIfNeeded()
        editor.draft = "invalid configuration"
        #expect(await editor.save() == false)
        #expect(editor.feedback?.tone == .error)
    }
}
