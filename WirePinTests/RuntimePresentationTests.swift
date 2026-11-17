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
}
