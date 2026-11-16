import Foundation
import WirePinCore

struct HelperHealthObservation: Equatable, Sendable {
    let requestID: UUID
    let serviceInstanceID: UUID
    let sequence: UInt64
    let observedAt: ContinuousInstant
    var runtimeVersions: WireGuardRuntimeVersions? = nil
}

actor HelperHealthClient {
    private struct Connection {
        let generation: UUID
        let transport: any HelperTransport
        var serviceInstance: UUID?
        var lastSequence: UInt64 = 0
    }
    private struct Pending {
        let token: UUID
        let generation: UUID
        let requestID: UUID
        let responseDeadline: RequestDeadline
        let continuation: CheckedContinuation<HelperHealthObservation, any Error>
        let timer: Task<Void, Never>
    }

    private let clock: any HelperClientClock
    private let makeRequestID: @Sendable () -> UUID
    private let transportFactory: HelperTransportFactory
    private var connection: Connection?
    private var pending: Pending?
    private var isClosed = false

    init(expectedHelper: ExactCodeIdentity, serviceName: String = HelperServiceIdentity.machServiceName) throws {
        try self.init(clock: SystemHelperClientClock(),
                      makeRequestID: { UUID() },
                      transportFactory: HelperXPCTransport.makeFactory(expectedHelper: expectedHelper, serviceName: serviceName))
    }

    init(clock: any HelperClientClock,
         makeRequestID: @escaping @Sendable () -> UUID,
         transportFactory: @escaping HelperTransportFactory) {
        self.clock = clock
        self.makeRequestID = makeRequestID
        self.transportFactory = transportFactory
    }

    func checkHealth() async throws -> HelperHealthObservation {
        try Task.checkCancellation()
        guard !isClosed else { throw HelperClientError.closed }
        guard pending == nil else { throw HelperClientError.busy }
        let token = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                register(token: token, continuation: continuation)
            }
        } onCancel: {
            Task { @concurrent in await self.cancel(token: token) }
        }
    }

    func close() {
        isClosed = true
        if pending != nil { finish(.failure(HelperClientError.closed), retireConnection: true) }
        else { retireConnection() }
    }

    private func register(token: UUID, continuation: CheckedContinuation<HelperHealthObservation, any Error>) {
        let request: HealthRequest
        let responseDeadline: RequestDeadline
        let data: Data
        do {
            let instant = try clock.now()
            let deadline = try RequestDeadline.after(nanoseconds: HelperProtocolLimits.maximumRequestNanoseconds, from: instant)
            responseDeadline = try deadline.responseDeadline()
            request = HealthRequest(requestID: makeRequestID(), deadline: deadline)
            data = try HealthCodec.encodeRequest(request)
        } catch {
            continuation.resume(throwing: HelperClientError.clockFailure)
            return
        }
        let needsActivation: Bool
        let activeConnection: Connection
        do {
            if let existing = connection {
                activeConnection = existing
                needsActivation = false
            } else {
                let generation = UUID()
                let transport = try transportFactory { [weak self] event in
                    await self?.receive(event, generation: generation)
                }
                activeConnection = Connection(generation: generation, transport: transport)
                connection = activeConnection
                needsActivation = true
            }
        } catch {
            continuation.resume(throwing: transportError(error))
            return
        }
        let generation = activeConnection.generation
        let clock = self.clock
        let timer = Task { @concurrent [weak self] in
            do {
                try await clock.sleep(until: responseDeadline)
                await self?.timerFinished(generation: generation, token: token, failed: false)
            } catch is CancellationError {
            } catch {
                await self?.timerFinished(generation: generation, token: token, failed: true)
            }
        }
        pending = Pending(token: token, generation: generation, requestID: request.requestID,
                          responseDeadline: responseDeadline, continuation: continuation, timer: timer)
        do {
            if needsActivation { try activeConnection.transport.activate() }
            try activeConnection.transport.send(data, requestID: request.requestID)
        } catch {
            finish(.failure(transportError(error)), retireConnection: true)
        }
    }

    private func cancel(token: UUID) {
        guard pending?.token == token else { return }
        finish(.failure(CancellationError()), retireConnection: true)
    }

    private func receive(_ event: HelperTransportEvent, generation: UUID) {
        guard !isClosed, connection?.generation == generation else { return }
        switch event {
        case .fault(let requestID, let fault):
            if let requestID, pending?.requestID != requestID { return }
            let error: HelperClientError = switch fault {
            case .peerRejected: .peerRejected
            case .connectionInterrupted: .connectionInterrupted
            case .connectionInvalidated: .connectionInvalidated
            case .transportFailure: .transportFailure
            case .oversizedReply: .invalidReply
            }
            if pending != nil { finish(.failure(error), retireConnection: true) }
            else { retireConnection() }
        case .reply(let localID, let data, let effectiveUID):
            guard let pending, pending.generation == generation, pending.requestID == localID else { return }
            guard effectiveUID == 0 else {
                finish(.failure(HelperClientError.peerRejected), retireConnection: true)
                return
            }
            let instant: ContinuousInstant
            do { instant = try responseInstant(for: pending.responseDeadline) }
            catch { finish(.failure(error), retireConnection: true); return }
            do {
                let reply = try HealthCodec.decodeReply(data)
                guard reply.requestID == pending.requestID, reply.sequence > 0,
                      connection?.serviceInstance == nil || connection?.serviceInstance == reply.serviceInstanceID,
                      reply.sequence > (connection?.lastSequence ?? 0) else {
                    throw HelperClientError.invalidReply
                }
                connection?.serviceInstance = reply.serviceInstanceID
                connection?.lastSequence = reply.sequence
                switch reply.outcome {
                case .failure(let code):
                    finish(.failure(HelperClientError.remoteFailure(code)), retireConnection: false)
                case .success(let health):
                    guard health.helperEffectiveUID == effectiveUID else {
                        throw HelperClientError.invalidReply
                    }
                    let observation = HelperHealthObservation(requestID: pending.requestID,
                        serviceInstanceID: reply.serviceInstanceID, sequence: reply.sequence, observedAt: instant, runtimeVersions: health.runtimeVersions)
                    finish(.success(observation), retireConnection: false)
                }
            } catch {
                finish(.failure(HelperClientError.invalidReply), retireConnection: true)
            }
        }
    }

    private func responseInstant(for deadline: RequestDeadline) throws -> ContinuousInstant {
        let instant: ContinuousInstant
        do { instant = try clock.now() }
        catch { throw HelperClientError.clockFailure }
        guard instant.bootSessionID == deadline.bootSessionID else { throw HelperClientError.clockFailure }
        guard instant.continuousNanoseconds < deadline.continuousNanoseconds else { throw HelperClientError.timedOut }
        return instant
    }

    private func timerFinished(generation: UUID, token: UUID, failed: Bool) {
        guard let pending, pending.generation == generation, pending.token == token else { return }
        if failed { finish(.failure(HelperClientError.clockFailure), retireConnection: true); return }
        do {
            _ = try responseInstant(for: pending.responseDeadline)
            finish(.failure(HelperClientError.clockFailure), retireConnection: true)
        } catch {
            finish(.failure(error), retireConnection: true)
        }
    }

    /// Clear ownership, revoke the waiter/connection, then resume exactly once, without suspension.
    private func finish(_ result: Result<HelperHealthObservation, any Error>, retireConnection: Bool) {
        guard let pending else { return }
        self.pending = nil
        pending.timer.cancel()
        if retireConnection { self.retireConnection() }
        pending.continuation.resume(with: result)
    }

    private func retireConnection() {
        let old = connection
        connection = nil
        old?.transport.invalidate()
    }

    private func transportError(_ error: any Error) -> HelperClientError {
        guard let error = error as? HelperClientError, error == .peerRejected else { return .transportFailure }
        return error
    }
}
