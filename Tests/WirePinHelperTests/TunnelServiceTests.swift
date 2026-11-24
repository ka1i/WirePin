import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePinHelper

struct TunnelServiceTests {
    @Test func deadlineExpiringDuringReconciliationRejectsConnect() async throws {
        let pendingDeadline = Mutex<RequestDeadline?>(nil)
        let reconciliationEnteredBeforeDeadline = Mutex(false)
        let reconciliationEndedAt = Mutex<UInt64?>(nil)
        let starts = Mutex<[UInt64]>([])
        let clock = Mutex(Date(timeIntervalSince1970: 100))
        var environment = TunnelService.Environment(
            load: { .init() }, save: { _ in }, source: { _ in Data("test-only source".utf8) },
            start: { _, _, _ in
                let instant = try SystemContinuousClock.continuousNanoseconds()
                starts.withLock { $0.append(instant) }
                return "test-only-device"
            }, stop: { _ in }, running: { _ in true })
        environment.now = { clock.withLock { $0 } }
        environment.discover = {
            // Initialization discovers immediately. Only the request's reconciliation waits.
            if let deadline = pendingDeadline.withLock({ $0 }) {
                let enteredAt = try SystemContinuousClock.continuousNanoseconds()
                reconciliationEnteredBeforeDeadline.withLock { $0 = enteredAt < deadline.continuousNanoseconds }
                // handle() reads the real continuous clock, not Environment.now.
                // Wait for that actual deadline rather than only advancing the wall-clock fixture.
                while try SystemContinuousClock.continuousNanoseconds() <= deadline.continuousNanoseconds {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                clock.withLock { $0 = $0.addingTimeInterval(31) }
                let endedAt = try SystemContinuousClock.continuousNanoseconds()
                reconciliationEndedAt.withLock { $0 = endedAt }
            }
            return []
        }
        let service = TunnelService(environment: environment)
        let instant = try ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(),
            continuousNanoseconds: SystemContinuousClock.continuousNanoseconds())
        let deadline = try RequestDeadline.after(nanoseconds: 1_000_000_000, from: instant)
        pendingDeadline.withLock { $0 = deadline }
        let request = TunnelRequest(deadline: deadline, operation: .connect(try InterfaceName("wg0")))
        let reply = try TunnelCodec.decode(TunnelReply.self, from: service.handle(TunnelCodec.encode(request)))
        try #require(reconciliationEnteredBeforeDeadline.withLock { $0 })
        let endedAt = try #require(reconciliationEndedAt.withLock { $0 })
        try #require(endedAt > deadline.continuousNanoseconds)
        #expect(throws: HelperProtocolError.deadlineExpired) {
            try deadline.validate(at: ContinuousInstant(bootSessionID: instant.bootSessionID, continuousNanoseconds: endedAt))
        }
        // Let any incorrectly accepted, entirely simulated operation finish before inspecting it.
        for _ in 0..<400 where service.snapshot().operationID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(service.snapshot().operationID == nil)
        let startTimes = starts.withLock { $0 }
        if case .failure = reply.outcome { } else {
            Issue.record("An expired connect request was accepted after reconciliation")
        }
        #expect(startTimes.isEmpty, "Expired requests must not reach the simulated network-start callback")
    }

    @Test func deadlineRejectedDeletionPreservesHistory() throws {
        let initial: [String: TimeInterval] = ["wg0": 42, "wg1": 9]
        let saved = Mutex<TunnelSnapshot?>(nil)
        let callbackReached = Mutex(false)
        let service = TunnelService(environment: .init(
            load: { .init(accumulatedSeconds: initial) },
            save: { value in saved.withLock { $0 = value } },
            source: { _ in Data() }, start: { _, _, _ in "test-only-device" },
            stop: { _ in }, running: { _ in false }))
        #expect(throws: HelperProtocolError.deadlineExpired) {
            try service.deleteConfiguration(InterfaceName("wg0")) {
                callbackReached.withLock { $0 = true }
                // This is the production validator's error type, before any unlink.
                throw HelperProtocolError.deadlineExpired
            }
        }
        try #require(callbackReached.withLock { $0 })
        let inMemory = service.snapshot().accumulatedSeconds
        let persisted = try #require(saved.withLock { $0?.accumulatedSeconds })
        #expect(inMemory == initial, "A pre-unlink deadline rejection must preserve accumulated time")
        #expect(persisted == initial, "The persisted history must also survive the rejected deletion")
    }

    @Test func failedOperationRetainsItsInterfaceForStatusPresentation() async throws {
        let name = try InterfaceName("wg0")
        let service = TunnelService(environment: .init(load: { .init() }, save: { _ in },
            source: { _ in throw POSIXError(.EIO) }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }, discover: { [] }))
        _ = try service.submit(.connect(name), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(service.snapshot().state == .failed)
        #expect(service.snapshot().target == name)
        #expect(try service.submit(.status, requestID: UUID()).target == name)
        #expect(service.snapshot().state == .failed)
        let recovered = TunnelService(environment: .init(load: { service.snapshot() }, save: { _ in },
            source: { _ in Data() }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }, discover: { [] }))
        #expect(recovered.snapshot().target == name)
    }

    @Test func discoveryCanRecoverAfterATemporaryProbeFailure() throws {
        let failing = Mutex(true)
        var environment = TunnelService.Environment(load: { .init() }, save: { _ in }, source: { _ in Data() },
            start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false })
        environment.discover = {
            if failing.withLock({ $0 }) { throw POSIXError(.EIO) }
            return []
        }
        let service = TunnelService(environment: environment)
        #expect(service.snapshot().state == .unknown)
        failing.withLock { $0 = false }
        #expect(try service.submit(.status, requestID: UUID()).state == .inactive)
    }

    @Test func deletingConfigurationClearsOnlyItsAccumulatedTime() throws {
        let saved = Mutex<TunnelSnapshot?>(nil)
        let service = TunnelService(environment: .init(load: { .init(accumulatedSeconds: ["wg0": 42, "wg1": 9]) },
            save: { value in saved.withLock { $0 = value } }, source: { _ in Data() }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }))
        try service.deleteConfiguration(InterfaceName("wg0")) { }
        #expect(service.snapshot().accumulatedSeconds["wg0"] == nil)
        #expect(saved.withLock { $0?.accumulatedSeconds["wg0"] == nil })
        #expect(service.snapshot().accumulatedSeconds["wg1"] == 9)
    }

    @Test func durationPersistenceFailureDoesNotDeleteTheConfiguration() throws {
        let fail = Mutex(false)
        let deleted = Mutex(false)
        let service = TunnelService(environment: .init(load: { .init(accumulatedSeconds: ["wg0": 42]) },
            save: { _ in if fail.withLock({ $0 }) { throw POSIXError(.EIO) } },
            source: { _ in Data() }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }))
        fail.withLock { $0 = true }
        #expect(throws: ConfigurationFailureCode.self) {
            try service.deleteConfiguration(InterfaceName("wg0")) { deleted.withLock { $0 = true } }
        }
        #expect(!deleted.withLock { $0 })
        #expect(service.snapshot().accumulatedSeconds["wg0"] == 42)
    }

    @Test func failedConfigurationDeletionRestoresAccumulatedTime() throws {
        let saved = Mutex<TunnelSnapshot?>(nil)
        let service = TunnelService(environment: .init(load: { .init(accumulatedSeconds: ["wg0": 42]) },
            save: { value in saved.withLock { $0 = value } }, source: { _ in Data() },
            start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }))
        #expect(throws: ConfigurationFailureCode.self) {
            try service.deleteConfiguration(InterfaceName("wg0")) { throw ConfigurationFailureCode.configurationConflict }
        }
        #expect(service.snapshot().accumulatedSeconds["wg0"] == 42)
        #expect(saved.withLock { $0?.accumulatedSeconds["wg0"] } == 42)
    }

    @Test func uncertainDeletionDoesNotRestoreTimeForAPossiblyRemovedConfiguration() throws {
        let saved = Mutex<TunnelSnapshot?>(nil)
        let service = TunnelService(environment: .init(load: { .init(accumulatedSeconds: ["wg0": 42]) },
            save: { value in saved.withLock { $0 = value } }, source: { _ in Data() },
            start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }))
        #expect(throws: ConfigurationDeletionUnconfirmed.self) {
            try service.deleteConfiguration(InterfaceName("wg0")) { throw ConfigurationDeletionUnconfirmed() }
        }
        #expect(service.snapshot().accumulatedSeconds["wg0"] == nil)
        #expect(saved.withLock { $0?.accumulatedSeconds["wg0"] } == nil)
    }

    @Test func missingActiveRecordRecoversTheOnlyManagedInterface() throws {
        let active = ActiveTunnel(name: try InterfaceName("wg0"), device: "utun7", revision: "revision", startedAt: Date())
        var environment = TunnelService.Environment(load: { .init() }, save: { _ in }, source: { _ in Data() },
            start: { _, _, _ in "" }, stop: { _ in }, running: { _ in true })
        environment.discover = { [active] }
        let service = TunnelService(environment: environment)
        #expect(service.snapshot().active == active)
        #expect(service.snapshot().state == .active)
    }

    @Test func multipleDiscoveredInterfacesAreUncertainAndAllCleanedUp() throws {
        let interfaces = try ["wg0", "wg1"].enumerated().map { index, name in
            ActiveTunnel(name: try InterfaceName(name), device: "utun\(index)", revision: "revision", startedAt: Date())
        }
        let live = Mutex(interfaces)
        var environment = TunnelService.Environment(load: { .init() }, save: { _ in }, source: { _ in Data() },
            start: { _, _, _ in "" }, stop: { active in live.withLock { $0.removeAll { $0.name == active.name } } },
            running: { active in live.withLock { $0.contains { $0.name == active.name } } })
        environment.discover = { live.withLock { $0 } }
        let service = TunnelService(environment: environment)
        #expect(service.snapshot().state == .unknown)
        try service.stopAll()
        #expect(live.withLock { $0.isEmpty })
        #expect(service.snapshot().state == .inactive)
    }

    @Test func failedDiscoveryNeverClaimsAnInactiveInterface() throws {
        var environment = TunnelService.Environment(load: { .init() }, save: { _ in }, source: { _ in Data() },
            start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false })
        environment.discover = { throw POSIXError(.EIO) }
        let service = TunnelService(environment: environment)
        #expect(service.snapshot().state == .unknown)
        #expect(throws: (any Error).self) { try service.stopAll() }
    }

    @Test func failedDownCanStillConfirmTheInterfaceStopped() async throws {
        let live = Mutex(true)
        let name = try InterfaceName("wg0")
        let active = ActiveTunnel(name: name, device: "utun1", revision: "revision", startedAt: Date())
        let service = TunnelService(environment: .init(load: { .init(active: active, state: .active) }, save: { _ in },
            source: { _ in Data() }, start: { _, _, _ in "" },
            stop: { _ in live.withLock { $0 = false }; throw POSIXError(.EIO) }, running: { _ in live.withLock { $0 } }))
        _ = try service.submit(.disconnect(name), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(service.snapshot().state == .inactive)
        #expect(service.snapshot().active == nil)
    }

    @Test func disconnectingAnotherInterfaceDoesNotInventAConnectionEvent() async throws {
        let active = ActiveTunnel(name: try InterfaceName("wg0"), device: "utun1", revision: "revision", startedAt: Date())
        let events = Mutex<[LogEvent]>([])
        var environment = TunnelService.Environment(load: { .init(active: active, state: .active) }, save: { _ in },
            source: { _ in Data() }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in true })
        environment.record = { event, _, _ in events.withLock { $0.append(event) } }
        let service = TunnelService(environment: environment)
        _ = try service.submit(.disconnect(InterfaceName("wg1")), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(service.snapshot().active?.name == active.name)
        #expect(events.withLock { $0 }.isEmpty)
    }

    @Test func switchingRecordsStoppingTheOldInterface() async throws {
        let first = try InterfaceName("wg0")
        let second = try InterfaceName("wg1")
        let active = ActiveTunnel(name: first, device: "utun1", revision: "revision", startedAt: Date())
        let live = Mutex(true)
        let events = Mutex<[(LogEvent, InterfaceName?)]>([])
        var environment = TunnelService.Environment(load: { .init(active: active, state: .active) }, save: { _ in },
            source: { _ in Data() }, start: { _, _, _ in live.withLock { $0 = true }; return "utun2" },
            stop: { _ in live.withLock { $0 = false } }, running: { _ in live.withLock { $0 } })
        environment.record = { event, name, _ in events.withLock { $0.append((event, name)) } }
        let service = TunnelService(environment: environment)
        _ = try service.submit(.connect(second), requestID: UUID())
        for _ in 0..<200 where events.withLock({ $0.count }) < 4 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(events.withLock { $0.map(\.0) } == [.connecting, .disconnecting, .disconnected, .connected])
        #expect(events.withLock { $0.map(\.1) } == [second, first, first, second])
    }

    @Test func invalidReplacementIsRejectedBeforeStoppingCurrentTunnel() async throws {
        let name = try InterfaceName("wg0")
        let active = ActiveTunnel(name: name, device: "utun1", revision: "revision", startedAt: Date())
        let stops = Mutex(0)
        var environment = TunnelService.Environment(load: { .init(active: active, state: .active) }, save: { _ in },
            source: { _ in Data("invalid".utf8) }, start: { _, _, _ in "utun2" },
            stop: { _ in stops.withLock { $0 += 1 } }, running: { _ in stops.withLock { $0 == 0 } })
        environment.executionRevision = { _ in throw TunnelFailure.invalidRequest }
        let service = TunnelService(environment: environment)
        _ = try service.submit(.connect(InterfaceName("wg1")), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(stops.withLock { $0 } == 0)
        #expect(service.snapshot().active?.name == name)
    }

    @Test func sourceReadFailureHasATerminalActivityEvent() async throws {
        let events = Mutex<[LogEntry]>([])
        var environment = TunnelService.Environment(load: { .init() }, save: { _ in },
            source: { _ in throw POSIXError(.EIO) }, start: { _, _, _ in "utun1" },
            stop: { _ in }, running: { _ in false })
        environment.record = { event, name, action in
            events.withLock { $0.append(LogEntry(source: .wireguard, event: event, interface: name, action: action)) }
        }
        let service = TunnelService(environment: environment)
        _ = try service.submit(.connect(InterfaceName("wg0")), requestID: UUID())
        for _ in 0..<200 where events.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(events.withLock { $0.map(\.event) } == [.connecting, .operationFailed])
        #expect(events.withLock { $0.last?.action } == .connect)
        #expect(events.withLock { $0.last?.line.hasSuffix("连接失败 · wg0") } == true)
    }

    @Test func disconnectCannotOverwriteUnreadableRecoveryState() throws {
        let saved = Mutex<[TunnelSnapshot]>([])
        let service = TunnelService(environment: .init(load: { throw POSIXError(.EIO) },
            save: { value in saved.withLock { $0.append(value) } }, source: { _ in Data() },
            start: { _, _, _ in "utun1" }, stop: { _ in }, running: { _ in true }))
        #expect(throws: TunnelFailure.unconfirmed) {
            try service.submit(.disconnect(InterfaceName("wg0")), requestID: UUID())
        }
        #expect(service.snapshot().state == .unknown)
        #expect(saved.withLock { $0.isEmpty })
    }

    @Test func unexpectedDisappearanceCountsOnlyLastConfirmedConnection() throws {
        let running = Mutex(true)
        let clock = Mutex(Date(timeIntervalSince1970: 142))
        let active = ActiveTunnel(name: try InterfaceName("wg0"), device: "utun42", revision: "revision",
            startedAt: Date(timeIntervalSince1970: 100), lastObservedAt: Date(timeIntervalSince1970: 140))
        var environment = TunnelService.Environment(load: { .init(active: active, state: .active) }, save: { _ in },
            source: { _ in Data() }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in running.withLock { $0 } })
        environment.now = { clock.withLock { $0 } }
        let service = TunnelService(environment: environment)
        running.withLock { $0 = false }
        clock.withLock { $0 = Date(timeIntervalSince1970: 500) }
        let result = try service.submit(.status, requestID: UUID())
        #expect(result.state == .inactive)
        #expect(result.accumulatedSeconds["wg0"] == 42)
    }

    @Test func stoppedSessionRecoveryPreservesLastConfirmedDuration() throws {
        let active = ActiveTunnel(name: try InterfaceName("wg0"), device: "utun42", revision: "revision", startedAt: Date(timeIntervalSince1970: 100), lastObservedAt: Date(timeIntervalSince1970: 142))
        let saved = Mutex<TunnelSnapshot?>(nil)
        let service = TunnelService(environment: .init(load: { .init(active: active, state: .active) }, save: { value in saved.withLock { $0 = value } },
            source: { _ in Data() }, start: { _, _, _ in "" }, stop: { _ in }, running: { _ in false }))
        #expect(service.snapshot().accumulatedSeconds["wg0"] == 42)
        #expect(saved.withLock { $0?.active == nil && $0?.state == .inactive })
    }
    @Test func exitedSessionCannotStartADelayedConnection() throws {
        let service = TunnelTestFixture().service()
        let session = UUID()
        _ = try service.submit(.stopForExit, requestID: UUID(), clientSessionID: session)
        #expect(throws: TunnelFailure.unconfirmed) {
            try service.submit(.connect(InterfaceName("wg0")), requestID: UUID(), clientSessionID: session)
        }
    }
    @Test func deletionReservationRejectsConcurrentConnect() throws {
        let fixture = TunnelTestFixture()
        let service = fixture.service()
        try service.deleteConfiguration(InterfaceName("wg0")) {
            #expect(throws: TunnelFailure.busy) { try service.submit(.connect(InterfaceName("wg0")), requestID: UUID()) }
        }
        #expect(fixture.starts.withLock { $0 } == 0)
    }
    @Test func unknownRecoveryStateCannotClaimSuccessfulExitOrStart() throws {
        let service = TunnelService(environment: .init(load: { throw POSIXError(.EIO) }, save: { _ in },
            source: { _ in Data() }, start: { _, _, _ in "utun1" }, stop: { _ in }, running: { _ in false }))
        #expect(throws: TunnelFailure.self) { try service.stopAll() }
        #expect(throws: TunnelFailure.self) { try service.submit(.connect(InterfaceName("wg0")), requestID: UUID()) }
    }

    @Test func recoveryAnchorIsSavedBeforeNetworkMutation() async throws {
        let saved = Mutex<TunnelSnapshot?>(nil)
        let sawAnchor = Mutex(false)
        let service = TunnelService(environment: .init(load: { .init() }, save: { value in saved.withLock { $0 = value } },
            source: { _ in Data("config".utf8) }, start: { name, _, _ in
                sawAnchor.withLock { $0 = saved.withLock { $0?.active?.name == name } }
                return "utun1"
            }, stop: { _ in }, running: { _ in true }))
        _ = try service.submit(.connect(InterfaceName("wg0")), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(sawAnchor.withLock { $0 })
    }
    @Test func duplicateConnectStartsOnceAndCancelTargetsOnlyCurrentOperation() async throws {
        let fixture = TunnelTestFixture()
        let service = fixture.service()
        let name = try InterfaceName("wg0")
        let id = UUID()
        _ = try service.submit(.connect(name), requestID: id)
        for _ in 0..<200 where fixture.starts.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        _ = try service.submit(.connect(name), requestID: id)
        _ = try service.submit(.cancel(id), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(fixture.starts.withLock { $0 } == 1)
        #expect(service.snapshot().operationID == nil)
        #expect(service.snapshot().active == nil)
    }

    @Test func failedStopKeepsRecoveryRecordAndDoesNotStartAnotherTunnel() async throws {
        let fixture = TunnelTestFixture()
        fixture.waitForCancel.withLock { $0 = false }
        let service = fixture.service()
        let first = try InterfaceName("wg0")
        _ = try service.submit(.connect(first), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(service.snapshot().active?.name == first)
        fixture.stopFails.withLock { $0 = true }
        _ = try service.submit(.connect(InterfaceName("wg1")), requestID: UUID())
        for _ in 0..<200 where service.snapshot().operationID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(fixture.starts.withLock { $0 } == 1)
        #expect(service.snapshot().active?.name == first)
        #expect(service.snapshot().failure != nil)
    }
}

private final class TunnelTestFixture: Sendable {
    let starts = Mutex(0)
    let waitForCancel = Mutex(true)
    let stopFails = Mutex(false)
    let running = Mutex(false)
    func service() -> TunnelService {
        TunnelService(environment: .init(load: { .init() }, save: { _ in }, source: { _ in Data("configuration".utf8) },
            start: { [self] _, _, cancel in
                starts.withLock { $0 += 1 }
                while waitForCancel.withLock({ $0 }) && !cancel() { Thread.sleep(forTimeInterval: 0.005) }
                if cancel() { throw CancellationError() }
                running.withLock { $0 = true }
                return "utun123"
            }, stop: { [self] _ in
                if stopFails.withLock({ $0 }) { throw POSIXError(.EIO) }
                running.withLock { $0 = false }
            }, running: { [self] _ in running.withLock { $0 } }))
    }
}
