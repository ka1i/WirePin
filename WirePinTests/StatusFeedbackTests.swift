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
}
