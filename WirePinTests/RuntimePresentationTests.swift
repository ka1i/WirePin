import Foundation
import Testing
import WirePinCore
@testable import WirePin

@MainActor struct RuntimePresentationTests {
    @Test func unknownRecoveryDoesNotClaimDisconnection() {
        let notice = ApplicationModel.recoveryNotice(for: TunnelSnapshot(state: .unknown))
        #expect(!notice.confirmed)
        #expect(!notice.message.contains("已核实没有"))
        #expect(ApplicationModel.recoveryNotice(for: TunnelSnapshot(state: .inactive)).confirmed)
    }
    @Test func localLogsClearWhenHelperIsUnavailable() async throws {
        let name = "WirePin.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = LogModel(defaults: defaults, perform: { _ in throw HelperClientError.transportFailure })
        model.record(.started)
        await model.clear()
        #expect(model.local.isEmpty)
        #expect(model.issue == .clearUnconfirmed)
    }
}
