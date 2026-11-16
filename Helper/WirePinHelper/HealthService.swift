import Foundation
import Synchronization
import WirePinCore

enum HealthServiceError: Error, Equatable {
    case clockUnavailable
    case replyEncodingFailed
}

/// Read-only health processing. Transport authentication belongs to the listener.
final class HealthService: Sendable {
    static let terminalRecordCapacity = 128

    private struct Record {
        let request: HealthRequest
        let reply: Data
    }

    private struct State {
        var sequence: UInt64 = 0
        var records: [UUID: Record] = [:]
        var insertionOrder: [UUID] = []
    }

    private let state = Mutex(State())
    private let instanceID = UUID()
    private let bootSessionID: UUID
    private let helperEffectiveUID: UInt32
    private let now: @Sendable () throws -> UInt64
    private let runtimeVersions: @Sendable () -> WireGuardRuntimeVersions?

    init(bootSessionID: UUID, helperEffectiveUID: UInt32, now: @escaping @Sendable () throws -> UInt64,
         runtimeVersions: @escaping @Sendable () -> WireGuardRuntimeVersions? = { nil }) {
        self.bootSessionID = bootSessionID
        self.helperEffectiveUID = helperEffectiveUID
        self.now = now
        self.runtimeVersions = runtimeVersions
    }

    func handle(_ data: Data) throws -> Data {
        let request: HealthRequest
        do {
            request = try HealthCodec.decodeRequest(data)
        } catch let error as HelperProtocolError {
            return try failure(error.failureCode, requestID: recoverRequestID(from: data))
        }

        let instant: ContinuousInstant
        do {
            instant = ContinuousInstant(bootSessionID: bootSessionID, continuousNanoseconds: try now())
        } catch {
            throw HealthServiceError.clockUnavailable
        }
        do {
            try request.deadline.validate(at: instant)
        } catch let error as HelperProtocolError {
            return try failure(error.failureCode, requestID: request.requestID)
        }

        return try state.withLock { state in
            if let record = state.records[request.requestID] {
                guard record.request == request else {
                    return try issue(.failure(.requestIDConflict), requestID: request.requestID, state: &state)
                }
                return record.reply
            }

            let reply = try issue(.success(HealthSuccess(helperEffectiveUID: helperEffectiveUID, runtimeVersions: runtimeVersions())),
                                  requestID: request.requestID, state: &state)
            if state.insertionOrder.count == Self.terminalRecordCapacity {
                let oldest = state.insertionOrder.removeFirst()
                state.records.removeValue(forKey: oldest)
            }
            state.insertionOrder.append(request.requestID)
            state.records[request.requestID] = Record(request: request, reply: reply)
            return reply
        }
    }

    /// The transport has discarded oversized input before queueing authenticated work.
    func rejectOversizedRequest() throws -> Data {
        try failure(.messageTooLarge, requestID: nil)
    }

    private func failure(_ code: HealthFailureCode, requestID: UUID?) throws -> Data {
        try state.withLock { state in
            let sequence = try HelperReplySequence.successor(of: state.sequence)
            let reply = try HealthReply.parsingFailure(requestID: requestID, serviceInstanceID: instanceID,
                                                     sequence: sequence, code: code)
            let data = try encode(reply)
            state.sequence = sequence
            return data
        }
    }

    private func issue(_ outcome: HealthOutcome, requestID: UUID, state: inout State) throws -> Data {
        let sequence = try HelperReplySequence.successor(of: state.sequence)
        let reply = HealthReply(requestID: requestID, serviceInstanceID: instanceID, sequence: sequence, outcome: outcome)
        let data = try encode(reply)
        state.sequence = sequence
        return data
    }

    private func encode(_ reply: HealthReply) throws -> Data {
        do { return try HealthCodec.encodeReply(reply) }
        catch { throw HealthServiceError.replyEncodingFailed }
    }

    private func recoverRequestID(from data: Data) -> UUID? {
        guard data.count <= HelperProtocolLimits.maximumMessageBytes else { return nil }
        struct Identity: Decodable { let requestID: UUID }
        return (try? JSONDecoder().decode(Identity.self, from: data))?.requestID
    }
}
