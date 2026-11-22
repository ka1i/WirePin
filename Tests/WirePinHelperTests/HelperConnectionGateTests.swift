import Foundation
import Synchronization
import XCTest
import WirePinCore
@testable import WirePinHelper

final class HelperConnectionGateTests: XCTestCase {
    func testNewControlConnectionDoesNotWaitBehindConfigurationIO() throws {
        let barrier = ConnectionGateReadBarrier(blockNext: false)
        let context = try ConnectionGateContext(barrier: barrier)
        let existing = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        XCTAssertTrue(context.gate.beginRequest(connection: existing))
        let drained = expectation(description: "health finishes")
        barrier.arm()
        context.gate.enqueueHealth(connection: existing, request: try context.request()) { _ in drained.fulfill() }
        XCTAssertEqual(barrier.started.wait(timeout: .now() + 1), .success)
        let admitted = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            if context.gate.admit(effectiveUID: 501) != nil { admitted.signal() }
        }
        XCTAssertEqual(admitted.wait(timeout: .now() + 1), .success)
        barrier.release.signal()
        wait(for: [drained], timeout: 2)
    }
    func testStatisticsCannotBlockCancellation() throws {
        let entered = DispatchSemaphore(value: 0)
        let release = Mutex(false)
        let cancelled = Mutex(false)
        let service = TunnelService(environment: .init(load: { .init() }, save: { _ in }, source: { _ in Data() },
            start: { _, _, cancel in
                entered.signal()
                while !release.withLock({ $0 }) && !cancel() { Thread.sleep(forTimeInterval: 0.005) }
                cancelled.withLock { $0 = cancel() }
                throw CancellationError()
            }, stop: { _ in }, running: { _ in false }))
        let context = try ConnectionGateContext(tunnels: service)
        let stats = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let cancel = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let id = UUID()
        _ = try service.submit(.connect(InterfaceName("wg0")), requestID: id)
        XCTAssertEqual(entered.wait(timeout: .now() + 1), .success)
        func data(_ operation: TunnelOperation) throws -> Data {
            try TunnelCodec.encode(TunnelRequest(deadline: RequestDeadline.after(nanoseconds: 30_000_000_000,
                from: ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(), continuousNanoseconds: SystemContinuousClock.continuousNanoseconds())), operation: operation))
        }
        XCTAssertTrue(context.gate.beginRequest(connection: stats))
        let statsDone = expectation(description: "statistics drained")
        context.gate.enqueueTunnel(connection: stats, request: try data(.statistics)) { _ in statsDone.fulfill() }
        Thread.sleep(forTimeInterval: 0.02)
        XCTAssertTrue(context.gate.beginRequest(connection: cancel))
        let cancelDone = DispatchSemaphore(value: 0)
        context.gate.enqueueTunnel(connection: cancel, request: try data(.cancel(id))) { _ in cancelDone.signal() }
        XCTAssertEqual(cancelDone.wait(timeout: .now() + 1), .success)
        Thread.sleep(forTimeInterval: 0.02)
        XCTAssertTrue(cancelled.withLock { $0 })
        release.withLock { $0 = true }
        wait(for: [statsDone], timeout: 2)
    }

    func testConfigurationRequestsUseAuthenticatedAdmissionAndBindingRevocation() throws {
        let context = try ConnectionGateContext()
        let connection = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let request = ConfigurationRequest(requestID: UUID(), deadline: RequestDeadline(bootSessionID: context.boot, continuousNanoseconds: 1_000), operation: .list)
        let data = try ConfigurationCodec.encodeRequest(request)
        for revoked in [false, true] {
            if revoked { context.observations.binding.withLock { $0 = nil } }
            XCTAssertTrue(context.gate.beginRequest(connection: connection))
            let completed = expectation(description: "configuration reply")
            let result = Mutex<Data?>(nil)
            context.gate.enqueueConfiguration(connection: connection, request: data) { reply in
                result.withLock { $0 = reply }
                completed.fulfill()
            }
            wait(for: [completed], timeout: 2)
            if revoked { XCTAssertNil(result.withLock { $0 }) }
            else {
                let reply = try ConfigurationCodec.decodeReply(XCTUnwrap(result.withLock { $0 }))
                XCTAssertEqual(reply.outcome, .listed(ConfigurationList(configurations: [])))
            }
        }
    }

    func testConfigurationCompletionReleasesAdmissionBeforeReply() throws {
        let context = try ConnectionGateContext()
        let connection = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        XCTAssertTrue(context.gate.beginRequest(connection: connection))
        let request = ConfigurationRequest(requestID: UUID(), deadline: RequestDeadline(bootSessionID: context.boot, continuousNanoseconds: 1_000), operation: .list)
        let completed = expectation(description: "next request admitted")
        let admitted = Mutex(false)
        context.gate.enqueueConfiguration(connection: connection, request: try ConfigurationCodec.encodeRequest(request)) { _ in
            admitted.withLock { $0 = context.gate.beginRequest(connection: connection) }
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
        XCTAssertTrue(admitted.withLock { $0 })
    }

    func testSeventeenthConnectionIsRejectedAndReleasedSlotCanBeReused() throws {
        let context = try ConnectionGateContext()
        let connections = (0..<16).compactMap { _ in context.gate.admit(effectiveUID: 501) }
        XCTAssertEqual(connections.count, 16)
        XCTAssertNil(context.gate.admit(effectiveUID: 501))
        context.gate.disconnect(connections[0])
        XCTAssertNotNil(context.gate.admit(effectiveUID: 501))
    }

    func testActualWrongUIDIsRejectedWithoutReplyOrBindingIO() throws {
        let context = try ConnectionGateContext()
        XCTAssertNil(context.gate.admit(effectiveUID: 0))
        XCTAssertNil(context.gate.admit(effectiveUID: 502))
        XCTAssertEqual(context.observations.loads.withLock { $0 }, 0)
    }

    func testEveryTrustFieldChangeOrMissingBindingRevokesAllConnectionsPermanently() throws {
        let changes: [(inout [String: Any]) -> Void] = [
            { $0["bindingID"] = UUID().uuidString },
            { $0["revision"] = String(repeating: "d", count: 40) },
            { $0["managedUID"] = 502 },
            { $0["app"] = ["signingIdentifier": "com.ixayda.WirePin", "cdhash": String(repeating: "d", count: 40)] },
            { $0["helper"] = ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": String(repeating: "d", count: 40)] }
        ]
        for change in changes {
            let context = try ConnectionGateContext()
            let first = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
            let second = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
            context.observations.binding.withLock { $0 = try? HelperTrustBinding.decode(from: bindingJSON(change)) }
            XCTAssertNil(try response(context, connection: first))
            XCTAssertNil(try response(context, connection: second))
            XCTAssertNil(context.gate.admit(effectiveUID: 501))
            XCTAssertEqual(context.observations.revocations.withLock { $0 }, 1)
        }
        let context = try ConnectionGateContext()
        let connection = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        context.observations.binding.withLock { $0 = nil }
        XCTAssertNil(try response(context, connection: connection))
        XCTAssertEqual(context.observations.revocations.withLock { $0 }, 1)
    }

    func testSecondActiveHealthIsRejectedBeforeBindingIO() throws {
        let context = try ConnectionGateContext()
        let connection = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        XCTAssertTrue(context.gate.beginRequest(connection: connection))
        let loads = context.observations.loads.withLock { $0 }
        XCTAssertFalse(context.gate.beginRequest(connection: connection))
        XCTAssertEqual(context.observations.loads.withLock { $0 }, loads)
        let completed = expectation(description: "first request completed")
        context.gate.enqueueHealth(connection: connection, request: try context.request()) { _ in completed.fulfill() }
        wait(for: [completed], timeout: 2)
        XCTAssertTrue(context.gate.beginRequest(connection: connection))
    }

    func testAuthorizedWireReplyAndTerminalFailureClosesConnectionWithoutReply() throws {
        let context = try ConnectionGateContext()
        let connection = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let reply = try HealthCodec.decodeReply(XCTUnwrap(try response(context, connection: connection)))
        XCTAssertEqual(reply.outcome, .success(HealthSuccess(helperEffectiveUID: 0)))
        let failed = try ConnectionGateContext(failClock: true)
        let doomed = try XCTUnwrap(failed.gate.admit(effectiveUID: 501))
        XCTAssertNil(try response(failed, connection: doomed))
        XCTAssertFalse(failed.gate.beginRequest(connection: doomed))
    }
    func testDisconnectDoesNotReleaseReservedHealthCapacityBeforeWorkCompletes() throws {
        let context = try ConnectionGateContext()
        var disconnected: [UUID] = []
        for _ in 0..<16 {
            let identifier = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
            XCTAssertTrue(context.gate.beginRequest(connection: identifier))
            context.gate.disconnect(identifier)
            disconnected.append(identifier)
        }
        let next = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        XCTAssertFalse(context.gate.beginRequest(connection: next))
        let completed = expectation(description: "disconnected work drains")
        completed.expectedFulfillmentCount = 16
        for identifier in disconnected {
            context.gate.enqueueHealth(connection: identifier, request: try context.request()) { data in
                XCTAssertNil(data)
                completed.fulfill()
            }
        }
        wait(for: [completed], timeout: 2)
        XCTAssertTrue(context.gate.beginRequest(connection: next))
    }

    func testConnectionCapacityIsReservedBeforeBlockedBindingIO() throws {
        let barrier = ConnectionGateReadBarrier()
        let context = try ConnectionGateContext(barrier: barrier)
        let rejected = expectation(description: "seventeenth admission rejected while IO blocked")
        rejected.assertForOverFulfill = true
        let completed = expectation(description: "bounded admissions drained")
        completed.expectedFulfillmentCount = 17
        for _ in 0..<17 {
            DispatchQueue.global().async {
                if context.gate.admit(effectiveUID: 501) == nil { rejected.fulfill() }
                completed.fulfill()
            }
        }
        XCTAssertEqual(barrier.started.wait(timeout: .now() + 2), .success)
        wait(for: [rejected], timeout: 2)
        barrier.release.signal()
        wait(for: [completed], timeout: 3)
        XCTAssertEqual(context.observations.loads.withLock { $0 }, 16)
    }

    func testConnectionChurnCannotAdmitHealthWhileOldWorkIsBlockedInBindingIO() throws {
        let barrier = ConnectionGateReadBarrier(blockNext: false)
        let context = try ConnectionGateContext(barrier: barrier)
        let old = try (0..<16).map { _ in try XCTUnwrap(context.gate.admit(effectiveUID: 501)) }
        for identifier in old { XCTAssertTrue(context.gate.beginRequest(connection: identifier)) }
        for identifier in old.dropFirst() { context.gate.disconnect(identifier) }
        let replacements = try (0..<15).map { _ in try XCTUnwrap(context.gate.admit(effectiveUID: 501)) }
        let drained = expectation(description: "reserved old work drains after IO")
        drained.expectedFulfillmentCount = 16
        barrier.arm()
        context.gate.enqueueHealth(connection: old[0], request: try context.request()) { _ in drained.fulfill() }
        XCTAssertEqual(barrier.started.wait(timeout: .now() + 2), .success)
        context.gate.disconnect(old[0])
        for identifier in replacements { XCTAssertFalse(context.gate.beginRequest(connection: identifier)) }
        for identifier in old.dropFirst() {
            context.gate.enqueueHealth(connection: identifier, request: try context.request()) { data in
                XCTAssertNil(data)
                drained.fulfill()
            }
        }
        barrier.release.signal()
        wait(for: [drained], timeout: 3)
        for identifier in replacements { XCTAssertTrue(context.gate.beginRequest(connection: identifier)) }
    }

    func testOversizedQueuedRequestReleasesStorageBeforeBindingIOAndUsesNormalReplySequence() throws {
        let barrier = ConnectionGateReadBarrier(blockNext: false)
        let context = try ConnectionGateContext(barrier: barrier)
        let blocking = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let oversized = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let firstResult = ConnectionGateResult()
        let oversizedResult = ConnectionGateResult()
        let drained = expectation(description: "both requests finish once")
        drained.expectedFulfillmentCount = 2
        drained.assertForOverFulfill = true
        XCTAssertTrue(context.gate.beginRequest(connection: blocking))
        barrier.arm()
        context.gate.enqueueHealth(connection: blocking, request: try context.request()) { data in
            firstResult.data.withLock { $0 = data }
            drained.fulfill()
        }
        XCTAssertEqual(barrier.started.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(context.gate.beginRequest(connection: oversized))
        let released = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        enqueueOversizedRequest(context, connection: oversized, released: released) { data in
            oversizedResult.data.withLock { $0 = data }
            completed.signal()
            drained.fulfill()
        }
        XCTAssertEqual(released.wait(timeout: .now() + 0.5), .success,
                       "oversized storage must be released while binding IO is still blocked")
        XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
        XCTAssertFalse(context.gate.beginRequest(connection: oversized))
        barrier.release.signal()
        wait(for: [drained], timeout: 3)

        let first = try HealthCodec.decodeReply(XCTUnwrap(firstResult.data.withLock { $0 }))
        let replyData = try XCTUnwrap(oversizedResult.data.withLock { $0 })
        let reply = try HealthCodec.decodeReply(replyData)
        XCTAssertEqual(reply.outcome, .failure(.messageTooLarge))
        XCTAssertNil(reply.requestID)
        XCTAssertEqual(reply.sequence, 2)
        XCTAssertEqual(first.sequence, 1)
        XCTAssertEqual(reply.serviceInstanceID, first.serviceInstanceID)
        XCTAssertLessThan(replyData.count, 512)
        XCTAssertFalse(String(decoding: replyData, as: UTF8.self).contains("private-input"))
        let next = try HealthCodec.decodeReply(XCTUnwrap(try response(context, connection: oversized)))
        XCTAssertEqual(next.sequence, 3)
        XCTAssertEqual(next.serviceInstanceID, first.serviceInstanceID)
    }

    func testOversizedQueuedRequestStillRevalidatesBindingBeforeReply() throws {
        let barrier = ConnectionGateReadBarrier(blockNext: false)
        let context = try ConnectionGateContext(barrier: barrier)
        let blocking = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let oversized = try XCTUnwrap(context.gate.admit(effectiveUID: 501))
        let drained = expectation(description: "revoked work drains without replies")
        drained.expectedFulfillmentCount = 2
        drained.assertForOverFulfill = true
        XCTAssertTrue(context.gate.beginRequest(connection: blocking))
        barrier.arm()
        context.gate.enqueueHealth(connection: blocking, request: try context.request()) { data in
            XCTAssertNil(data)
            drained.fulfill()
        }
        XCTAssertEqual(barrier.started.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(context.gate.beginRequest(connection: oversized))
        let released = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        enqueueOversizedRequest(context, connection: oversized, released: released) { data in
            XCTAssertNil(data)
            completed.signal()
            drained.fulfill()
        }
        XCTAssertEqual(released.wait(timeout: .now() + 0.5), .success,
                       "revocation must not be needed to release oversized storage")
        context.observations.binding.withLock { $0 = nil }
        XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
        barrier.release.signal()
        wait(for: [drained], timeout: 3)
        XCTAssertEqual(context.observations.revocations.withLock { $0 }, 1)
        XCTAssertFalse(context.gate.beginRequest(connection: oversized))
        XCTAssertNil(context.gate.admit(effectiveUID: 501))
    }

    private func enqueueOversizedRequest(_ context: ConnectionGateContext, connection: UUID,
                                        released: DispatchSemaphore,
                                        completion: @escaping @Sendable (Data?) -> Void) {
        autoreleasepool {
            let count = HelperProtocolLimits.maximumMessageBytes + 1
            let storage = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 1)
            storage.initializeMemory(as: UInt8.self, repeating: 0x20, count: count)
            let prefix = Data(#"{"requestID":"A925859E-D7B8-41C9-9B49-2EF8058F7925","private-input":true}"#.utf8)
            prefix.withUnsafeBytes { bytes in storage.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count) }
            let request = Data(bytesNoCopy: storage, count: count, deallocator: .custom { bytes, _ in
                bytes.deallocate()
                released.signal()
            })
            context.gate.enqueueHealth(connection: connection, request: request, completion: completion)
        }
    }

    private func response(_ context: ConnectionGateContext, connection: UUID) throws -> Data? {
        guard context.gate.beginRequest(connection: connection) else { return nil }
        let completed = expectation(description: "health completed once")
        completed.assertForOverFulfill = true
        let result = ConnectionGateResult()
        context.gate.enqueueHealth(connection: connection, request: try context.request()) { data in
            result.data.withLock { $0 = data }
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
        return result.data.withLock { $0 }
    }
}

private final class ConnectionGateResult: Sendable { let data = Mutex<Data?>(nil) }

private final class ConnectionGateContext: Sendable {
    let observations: ConnectionGateObservations
    let gate: HelperConnectionGate
    let files: ConfigurationStoreFixture
    let boot = UUID(uuidString: "CD966BB8-E8C7-4218-A7AF-15ECF31D8C2A")!

    init(failClock: Bool = false, barrier: ConnectionGateReadBarrier? = nil, tunnels: TunnelService? = nil) throws {
        files = try ConfigurationStoreFixture()
        let initial = try HelperTrustBinding.decode(from: bindingJSON())
        let observations = ConnectionGateObservations(binding: initial)
        self.observations = observations
        let service = HealthService(bootSessionID: boot, helperEffectiveUID: 0, now: {
            if failClock { throw HealthServiceError.clockUnavailable }
            return 100
        })
        gate = HelperConnectionGate(binding: initial, loadBinding: {
            barrier?.waitOnce()
            observations.loads.withLock { $0 += 1 }
            return try observations.binding.withLock { value in
                guard let value else { throw HelperTrustError.invalidBinding }
                return value
            }
        }, service: service, configurationService: ConfigurationService(store: files.store(), bootSessionID: boot, now: { 100 }), tunnelService: tunnels, onRevoke: { observations.revocations.withLock { $0 += 1 } })
    }

    func request() throws -> Data {
        try HealthCodec.encodeRequest(HealthRequest(requestID: UUID(), deadline: RequestDeadline(bootSessionID: boot, continuousNanoseconds: 1_000)))
    }
}

private final class ConnectionGateObservations: Sendable {
    let binding: Mutex<HelperTrustBinding?>
    let loads = Mutex(0)
    let revocations = Mutex(0)
    init(binding: HelperTrustBinding) { self.binding = Mutex(binding) }
}

private final class ConnectionGateReadBarrier: Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let first: Mutex<Bool>
    init(blockNext: Bool = true) { first = Mutex(blockNext) }
    func arm() { first.withLock { $0 = true } }
    func waitOnce() {
        let shouldWait = first.withLock { first in
            let previous = first
            first = false
            return previous
        }
        if shouldWait { started.signal(); release.wait() }
    }
}
