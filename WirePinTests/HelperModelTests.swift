import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct HelperModelTests {
    @Test func unsuccessfulSetupRefreshesInstallationEvidence() async {
        let presence = Mutex(HelperInstallationPresence.missing)
        let health = HelperHealthModel(inspectInstallation: { presence.withLock { $0 } }) {
            throw HelperClientError.transportFailure
        }
        for _ in 0..<4 { await health.refresh() }
        #expect(health.serviceStatus == .notInstalled)
        let model = HelperModel(health: health) { operation in
            presence.withLock { $0 = .residue }
            return Self.receipt(operation, .rollbackIncomplete, installation: .needsRepair, registration: .unknown)
        }
        await model.run(.repair)
        #expect(model.state == .failed(.repair, .rollbackIncomplete))
        #expect(health.serviceStatus == .needsRepair)
    }

    @Test func aHealthyHelperCanStillBeUpdatedThroughTheSameOperation() async {
        let calls = Mutex(0)
        let health = HelperHealthModel { Self.observation() }
        await health.refresh()
        let model = HelperModel(health: health) { operation in
            calls.withLock { $0 += 1 }
            return Self.receipt(operation, .completed, installation: .installed, registration: .registered)
        }
        await model.run(.repair)
        #expect(calls.withLock { $0 } == 1)
        #expect(model.state == .completed(.repair))
    }

    @Test func cancelledSetupDoesNotStartHealthVerification() async {
        let health = HelperHealthModel { Issue.record("Cancelled authorization must not trigger a health check"); return Self.observation() }
        let model = HelperModel(health: health) { _ in throw HelperInstallError.authorizationCancelled }
        await model.run(.repair)
        #expect(model.state == .cancelled(.repair))
        #expect(health.state == .unchecked)
    }

    @Test(arguments: [HelperMaintenanceOutcome.busy, .rejected, .failed, .rollbackIncomplete, .unconfirmed])
    func unsuccessfulSetupNeverReportsCompletionEvenIfTheOldHelperResponds(outcome: HelperMaintenanceOutcome) async {
        let health = HelperHealthModel { Self.observation() }
        let model = HelperModel(health: health) { operation in
            Self.receipt(operation, outcome, installation: .installed, registration: .registered)
        }
        await model.run(.repair)
        #expect(model.state == .failed(.repair, outcome))
        #expect(health.state == .responding)
    }

    @Test func repeatedSetupDoesNotSubmitASecondOperation() async {
        let gate = HelperSetupTestGate()
        let health = HelperHealthModel { Self.observation() }
        let model = HelperModel(health: health) { operation in
            await gate.wait()
            return Self.receipt(operation, .completed, installation: .installed, registration: .registered)
        }
        let operation = Task { await model.run(.repair) }
        await gate.waitUntilStarted()
        #expect(model.isRunning)
        #expect(ApplicationModel(helper: model).hasBlockingOperation)
        await model.run(.repair)
        #expect(await gate.count == 1)
        await gate.release()
        await operation.value
        #expect(model.state == .completed(.repair))
    }

    @Test func repairRestartsHealthChecksAfterAutomaticRetriesAreExhausted() async {
        let available = Mutex(false)
        let health = HelperHealthModel {
            guard available.withLock({ $0 }) else { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        for _ in 0..<4 { await health.refresh() }
        let model = HelperModel(health: health) { operation in
            available.withLock { $0 = true }
            return Self.receipt(operation, .completed, installation: .installed, registration: .registered)
        }
        await model.run(.repair)
        #expect(model.state == .completed(.repair))
        #expect(health.state == .responding)
    }

    @Test func repairNeedsHealthyServiceAfterCompletedReceipt() async {
        let health = HelperHealthModel { throw HelperClientError.timedOut }
        let model = HelperModel(health: health) { operation in
            Self.receipt(operation, .completed, installation: .installed, registration: .registered)
        }
        await model.run(.repair)
        #expect(model.state == .unconfirmed(.repair))
        #expect(!model.isRunning)
    }

    @Test func uninstallChecksAbsenceAndPreservesUncertainty() async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { operation in
            Self.receipt(operation, .completed, installation: .absent, registration: .unknown)
        }
        await model.run(.uninstall)
        #expect(model.state == .unconfirmed(.uninstall))
    }

    @Test func cancellationDoesNotReportSuccess() async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { _ in throw HelperInstallError.authorizationCancelled }
        await model.run(.restart)
        #expect(model.state == .cancelled(.restart))
        #expect(model.report == nil)
    }

    @Test func diagnosticsKeepUnknownDistinctFromAbsent() async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { operation in
            Self.receipt(operation, .completed, installation: .unknown, registration: .unknown)
        }
        await model.run(.inspect)
        #expect(model.state == .completed(.inspect))
        #expect(model.diagnosticText.contains("未知"))
        #expect(!model.diagnosticText.contains("未安装"))
    }

    @Test(arguments: [HelperRegistration.absent, .registered, .unknown])
    func diagnosticsDoNotTreatAnUnreachableRegisteredServiceAsStopped(registration: HelperRegistration) async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { operation in
            Self.receipt(operation, .completed, installation: .installed, registration: registration)
        }
        await model.run(.inspect)
        if registration == .absent {
            #expect(model.diagnosticText.contains("运行：未运行"))
        } else {
            #expect(model.diagnosticText.contains("运行：无法确认"))
            #expect(!model.diagnosticText.contains("运行：未运行"))
        }
    }

    @Test func diagnosticsKeepMissingRuntimeAndInterfaceObservationsUnknown() async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { operation in
            Self.receipt(operation, .completed, installation: .unknown, registration: .unknown)
        }
        await model.run(.inspect)
        #expect(model.diagnosticText.contains("wg：尚未确认"))
        #expect(model.diagnosticText.contains("## 活动接口\n尚未确认"))
        #expect(!model.diagnosticText.contains("## 活动接口\n无"))
    }

    @Test func diagnosticCopyKeepsRuntimeVersionsAndCommandDetailsInTheirGroups() async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { operation in
            HelperMaintenanceReceipt(requestID: UUID(), operation: operation, outcome: .completed,
                report: HelperDiagnosticReport(installation: .installed, registration: .registered,
                    identityMatches: true, installedRevision: String(repeating: "a", count: 40),
                    events: [.started, .repaired],
                    runtimeVersions: WireGuardRuntimeVersions(wireGuardTools: "1.0.20260223", wireguardGo: "0.0.20250522", bash: "5.3.0"),
                    runningInterfaces: [],
                    commands: [CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1,
                        durationMilliseconds: 25, standardError: "operation failed")]))
        }
        await model.run(.inspect)
        let text = model.diagnosticText
        #expect(text.hasPrefix("## 系统\nmacOS："))
        #expect(text.contains("## WireGuard Tools\nwg：1.0.20260223\nwg-quick：1.0.20260223\nwireguard-go：0.0.20250522"))
        #expect(text.contains("## 活动接口\n无"))
        #expect(text.contains("## 最近服务事件\n服务启动\n安装或修复完成"))
        #expect(text.contains("## 最近运行命令\nwg-quick up 失败 · 25 ms · 退出码 1\n  stderr | operation failed"))
    }

    @Test func receiptMustContainRequestedOperationAndReport() async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { _ in
            HelperMaintenanceReceipt(requestID: UUID(), operation: .uninstall, outcome: .completed)
        }
        await model.run(.repair)
        #expect(model.state == .unconfirmed(.repair))
    }

    @Test(arguments: HelperMaintenanceOperation.allCases)
    func rejectedMaintenanceKeepsItsRequestedOperation(operation: HelperMaintenanceOperation) async {
        let health = HelperHealthModel { throw HelperClientError.transportFailure }
        let model = HelperModel(health: health) { requested in
            Self.receipt(requested, .rejected, installation: .unknown, registration: .unknown)
        }
        await model.run(operation)
        #expect(model.state == .failed(operation, .rejected))
        #expect(model.state.operation == operation)
    }

    nonisolated private static func receipt(_ operation: HelperMaintenanceOperation, _ outcome: HelperMaintenanceOutcome,
                         installation: HelperInstallationCondition, registration: HelperRegistration) -> HelperMaintenanceReceipt {
        HelperMaintenanceReceipt(requestID: UUID(), operation: operation, outcome: outcome,
            report: HelperDiagnosticReport(installation: installation, registration: registration))
    }

    nonisolated private static func observation() -> HelperHealthObservation {
        HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
            observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
    }
}

private actor HelperSetupTestGate {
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
