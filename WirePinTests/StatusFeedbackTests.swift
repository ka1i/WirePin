import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct StatusFeedbackTests {
    @Test func installReceiptDoesNotLookSuccessfulUntilHealthIsVerified() async {
        let health = HelperHealthModel { throw HelperHealthClientError.timedOut }
        let installation = HelperModel(health: health) {
            FirstInstallReceipt(requestID: UUID(), outcome: .installed)
        }
        await installation.install()
        #expect(installation.statusTone == .warning)
        #expect(health.statusTone == .warning)
    }

    @Test func cancelledInstallationIsNeutral() async {
        let health = HelperHealthModel { throw HelperHealthClientError.timedOut }
        let installation = HelperModel(health: health) { throw HelperInstallError.authorizationCancelled }
        await installation.install()
        #expect(installation.statusTone == .neutral)
    }

    @Test func aRejectedInstallAndAnOccupiedDestinationHaveDifferentFeedback() async {
        for (outcome, tone) in [(FirstInstallOutcome.rejected, StatusTone.error), (.occupied, .warning)] {
            let health = HelperHealthModel { throw HelperHealthClientError.timedOut }
            let installation = HelperModel(health: health) {
                FirstInstallReceipt(requestID: UUID(), outcome: outcome)
            }
            await installation.install()
            #expect(installation.statusTone == tone)
        }
    }
}
