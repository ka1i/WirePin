import Foundation
import Synchronization
import WirePinCore
@testable import WirePin

/// A queued signal makes each test wait for an observable boundary, never scheduler yields.
final class HelperTestMailbox<Value: Sendable>: Sendable {
    private struct State {
        var values: [Value] = []
        var receivers: [CheckedContinuation<Value, Never>] = []
    }
    private let state = Mutex(State())
    func send(_ value: Value) {
        let receiver = state.withLock { state -> CheckedContinuation<Value, Never>? in
            if !state.receivers.isEmpty { return state.receivers.removeFirst() }
            state.values.append(value)
            return nil
        }
        receiver?.resume(returning: value)
    }
    func next() async -> Value {
        await withCheckedContinuation { continuation in
            let value = state.withLock { state -> Value? in
                if !state.values.isEmpty { return state.values.removeFirst() }
                state.receivers.append(continuation)
                return nil
            }
            if let value { continuation.resume(returning: value) }
        }
    }
}

final class ManualHelperClock: HelperClientClock, Sendable {
    struct Waiter {
        let deadline: RequestDeadline
        let continuation: CheckedContinuation<Void, any Error>
    }
    private struct State {
        var instant = ContinuousInstant(bootSessionID: HelperClientFixture.boot, continuousNanoseconds: 100)
        var fails = false
        var waiters: [UUID: Waiter] = [:]
    }
    private let state = Mutex(State())
    let sleepStarted = HelperTestMailbox<RequestDeadline>()
    let sleepCancelled = HelperTestMailbox<Void>()
    var activeSleeps: Int { state.withLock { $0.waiters.count } }
    func now() throws -> ContinuousInstant {
        try state.withLock { state in
            if state.fails { throw HelperHealthClientError.clockFailure }
            return state.instant
        }
    }
    func set(_ nanoseconds: UInt64, boot: UUID = HelperClientFixture.boot) {
        state.withLock { $0.instant = ContinuousInstant(bootSessionID: boot, continuousNanoseconds: nanoseconds) }
    }
    func fail() { state.withLock { $0.fails = true } }
    func sleep(until deadline: RequestDeadline) async throws {
        let id = UUID()
        let cancelled = Mutex(false)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let accepted = cancelled.withLock { cancelled in
                    if cancelled { return false }
                    state.withLock { $0.waiters[id] = Waiter(deadline: deadline, continuation: continuation) }
                    return true
                }
                if accepted { sleepStarted.send(deadline) }
                else { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            let waiter = self.state.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.continuation.resume(throwing: CancellationError())
            self.sleepCancelled.send(())
        }
    }
    /// Fails the currently registered timer waiters; cancelled waiters have been removed.
    func failSleep() {
        let waiters = state.withLock { state in
            let values = Array(state.waiters.values)
            state.waiters.removeAll()
            return values
        }
        for waiter in waiters { waiter.continuation.resume(throwing: HelperHealthClientError.clockFailure) }
    }
    func fire() {
        let waiters = state.withLock { state in
            let values = Array(state.waiters.values)
            state.waiters.removeAll()
            return values
        }
        for waiter in waiters { waiter.continuation.resume() }
    }
}

final class FakeHelperTransport: HelperHealthTransport, Sendable {
    struct Sent: Sendable { let data: Data; let requestID: UUID }
    struct State { var active = false; var invalidated = false; var sendCount = 0; var activationCount = 0 }
    let sink: @Sendable (HelperTransportEvent) async -> Void
    let sent = HelperTestMailbox<Sent>()
    private let state = Mutex(State())
    let activationError: HelperHealthClientError?
    let sendError: HelperHealthClientError?
    var snapshot: State { state.withLock { $0 } }
    init(sink: @escaping @Sendable (HelperTransportEvent) async -> Void,
         activationError: HelperHealthClientError? = nil, sendError: HelperHealthClientError? = nil) {
        self.activationError = activationError
        self.sendError = sendError
        self.sink = sink
    }
    func activate() throws {
        state.withLock { $0.active = true; $0.activationCount += 1 }
        if let activationError { throw activationError }
    }
    func sendHealth(_ data: Data, requestID: UUID) throws {
        state.withLock { $0.sendCount += 1 }
        sent.send(Sent(data: data, requestID: requestID))
        if let sendError { throw sendError }
    }
    func invalidate() { state.withLock { $0.invalidated = true } }
    func emit(_ event: HelperTransportEvent) async { await sink(event) }
    func reply(_ requestID: UUID, sequence: UInt64 = 1, instance: UUID = HelperClientFixture.instance,
               uid: UInt32 = 0, reportedUID: UInt32 = 0, outcome: HealthOutcome? = nil) async throws {
        let data = try HealthCodec.encodeReply(HealthReply(requestID: requestID, serviceInstanceID: instance,
            sequence: sequence, outcome: outcome ?? .success(HealthSuccess(helperEffectiveUID: reportedUID))))
        await emit(.reply(requestID: requestID, data: data, effectiveUID: uid))
    }
}

final class HelperTestCounter: Sendable {
    private let state = Mutex(0)
    var value: Int { state.withLock { $0 } }
    func increment() { state.withLock { $0 += 1 } }
}

final class HelperClientFixture: Sendable {
    static let boot = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    static let instance = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    let clock = ManualHelperClock()
    let connections = HelperTestMailbox<FakeHelperTransport>()
    let client: HelperHealthClient
    private let creationCount = HelperTestCounter()
    var createdCount: Int { creationCount.value }
    init(factoryError: HelperHealthClientError? = nil, activationError: HelperHealthClientError? = nil,
         sendError: HelperHealthClientError? = nil, makeRequestID: @escaping @Sendable () -> UUID = { UUID() }) {
        let connections = self.connections
        let creationCount = self.creationCount
        client = HelperHealthClient(clock: clock, makeRequestID: makeRequestID) { sink in
            creationCount.increment()
            if let factoryError { throw factoryError }
            let transport = FakeHelperTransport(sink: sink,
                                                activationError: activationError, sendError: sendError)
            connections.send(transport)
            return transport
        }
    }
    func begin() async -> (Task<HelperHealthObservation, any Error>, FakeHelperTransport, FakeHelperTransport.Sent) {
        let task = Task { try await client.checkHealth() }
        let connection = await connections.next()
        let sent = await connection.sent.next()
        return (task, connection, sent)
    }
}
