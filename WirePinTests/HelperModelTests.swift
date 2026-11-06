import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct HelperModelTests {
    @Test func installationStartsANewCheckAfterAutomaticRetriesAreExhausted() async {
        let installed = Mutex(false)
        let health = HelperHealthModel {
            guard installed.withLock({ $0 }) else { throw HelperHealthClientError.transportFailure }
            return observation()
        }
        for _ in 0..<4 { await health.refresh() }
        let model = HelperModel(health: health) {
            installed.withLock { $0 = true }
            return FirstInstallReceipt(requestID: UUID(), outcome: .installed)
        }
        await model.install()
        #expect(model.state == .installed)
        #expect(health.state == .responding)
    }

    @Test func installationRequiresAnAuthenticatedHealthReply() async {
        let health = HelperHealthModel { throw HelperHealthClientError.timedOut }
        let model = HelperModel(health: health) {
            FirstInstallReceipt(requestID: UUID(), outcome: .installed)
        }
        await model.install()
        #expect(model.state == .unconfirmed)
        #expect(health.state == .failed(.timedOut))
    }

    @Test func successfulHealthConfirmsInstallation() async {
        let health = HelperHealthModel { observation() }
        let model = HelperModel(health: health) {
            FirstInstallReceipt(requestID: UUID(), outcome: .installed)
        }
        await model.install()
        #expect(model.state == .installed)
        #expect(health.state == .responding)
    }

    @Test func cancelledAuthorizationDoesNotCheckOrClaimInstallation() async {
        let health = HelperHealthModel { Issue.record("Cancellation must not start health verification"); return observation() }
        let model = HelperModel(health: health) { throw HelperInstallError.authorizationCancelled }
        await model.install()
        #expect(model.state == .cancelled)
        #expect(health.state == .unchecked)
    }

    @Test func repeatedClickWhileInstallingDoesNotSubmitTwice() async {
        let gate = InstallTestGate()
        let health = HelperHealthModel { observation() }
        let model = HelperModel(health: health) {
            await gate.wait()
            return FirstInstallReceipt(requestID: UUID(), outcome: .installed)
        }
        let operation = Task { await model.install() }
        await gate.waitUntilStarted()
        #expect(model.isInstalling)
        await model.install()
        #expect(await gate.count == 1)
        await gate.release()
        await operation.value
        #expect(model.state == .installed)
    }

    @Test(arguments: [FirstInstallOutcome.occupied, .rejected, .failed, .rollbackIncomplete])
    func unsuccessfulReceiptNeverClaimsReady(_ outcome: FirstInstallOutcome) async {
        let health = HelperHealthModel { observation() }
        let model = HelperModel(health: health) { FirstInstallReceipt(requestID: UUID(), outcome: outcome) }
        await model.install()
        #expect(model.state == .failed(outcome))
        #expect(health.state == .responding)
        #expect(!model.message.contains("未安装"))
    }
}

private func observation() -> HelperHealthObservation {
    HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                            observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
}

private actor InstallTestGate {
    var count = 0
    private var continuation: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    func wait() async {
        count += 1
        await withCheckedContinuation { continuation = $0; started?.resume(); started = nil }
    }
    func waitUntilStarted() async {
        if count > 0 { return }
        await withCheckedContinuation { started = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}
