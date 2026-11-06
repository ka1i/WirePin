import Foundation
import WirePinCore

protocol HelperClientClock: Sendable {
    func now() throws -> ContinuousInstant
    /// Waits to an absolute response deadline, including time spent asleep. Cancellation must wake it.
    /// Response deadlines may initially be 35 seconds away; request validation's 30-second cap does not apply.
    func sleep(until deadline: RequestDeadline) async throws
}

struct SystemHelperClientClock: HelperClientClock {
    func now() throws -> ContinuousInstant {
        do {
            let boot = try SystemContinuousClock.bootSessionID()
            return ContinuousInstant(bootSessionID: boot, continuousNanoseconds: try SystemContinuousClock.continuousNanoseconds())
        } catch { throw HelperHealthClientError.clockFailure }
    }

    func sleep(until deadline: RequestDeadline) async throws {
        let continuousClock = ContinuousClock()
        while true {
            try Task.checkCancellation()
            let anchor = continuousClock.now
            let instant = try now()
            guard instant.bootSessionID == deadline.bootSessionID else { throw HelperHealthClientError.clockFailure }
            guard instant.continuousNanoseconds < deadline.continuousNanoseconds else { return }
            let remaining = deadline.continuousNanoseconds - instant.continuousNanoseconds
            let chunk = Int64(min(remaining, UInt64(Int64.max)))
            try await continuousClock.sleep(until: anchor.advanced(by: .nanoseconds(chunk)), tolerance: .zero)
        }
    }
}
