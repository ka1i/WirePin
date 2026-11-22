import Foundation
import Synchronization
import WirePinCore

/// Serialized by its lock, including replay decisions and the filesystem commit.
final class ConfigurationService: Sendable {
    private struct Record { let fingerprint: String; let reply: Data }
    private struct State { var sequence: UInt64 = 0; var records: [UUID: Record] = [:]; var order: [UUID] = [] }
    private let state = Mutex(State())
    private let store: ConfigurationStore
    private let bootSessionID: UUID
    private let now: @Sendable () throws -> UInt64
    private let instanceID = UUID()
    private static let replayCapacity = 128

    init(store: ConfigurationStore, bootSessionID: UUID, now: @escaping @Sendable () throws -> UInt64) {
        self.store = store; self.bootSessionID = bootSessionID; self.now = now
    }

    func handle(_ data: Data, authorize: () throws -> Void = {}) throws -> Data {
        try state.withLock { state in
            let request: ConfigurationRequest
            do { request = try ConfigurationCodec.decodeRequest(data) }
            catch let error as HelperProtocolError { return try reply(.failure(ConfigurationFailureCode(error)), id: recoverID(data), state: &state) }
            catch { return try reply(.failure(.invalidRequest), id: recoverID(data), state: &state) }
            do { try authorize(); try validateDeadline(request) }
            catch let error as HelperProtocolError { return try reply(.failure(ConfigurationFailureCode(error)), id: request.requestID, state: &state) }
            catch let code as ConfigurationFailureCode { return try reply(.failure(code), id: request.requestID, state: &state) }
            catch { return try reply(.failure(.storageUnavailable), id: request.requestID, state: &state) }
            let fingerprint = ConfigurationRevision.digest(try ConfigurationCodec.encodeRequest(request))
            if let record = state.records[request.requestID] {
                guard record.fingerprint == fingerprint else { return try reply(.failure(.requestIDConflict), id: request.requestID, state: &state) }
                return record.reply
            }
            let outcome: ConfigurationOutcome
            do {
                switch request.operation {
                case .list: outcome = .listed(try store.list(validateRequest: { try authorize(); try self.validateDeadline(request) }))
                case .details(let name):
                    outcome = .details(try store.details(name, validateRequest: { try authorize(); try self.validateDeadline(request) }))
                case .importConfiguration(let name, let source, let displayName):
                    outcome = .imported(try store.importConfiguration(source, name: name, displayName: displayName, validateRequest: { try authorize(); try self.validateDeadline(request) }))
                }
            } catch let error as HelperProtocolError { outcome = .failure(ConfigurationFailureCode(error)) }
            catch let code as ConfigurationFailureCode { outcome = .failure(code) }
            catch { outcome = .failure(.storageUnavailable) }
            let encoded: Data
            do { encoded = try reply(outcome, id: request.requestID, state: &state) }
            catch HelperProtocolError.messageTooLarge { return try reply(.failure(.capacityExceeded), id: request.requestID, state: &state) }
            if case .importConfiguration = request.operation {
                if state.order.count == Self.replayCapacity { state.records.removeValue(forKey: state.order.removeFirst()) }
                state.order.append(request.requestID)
                state.records[request.requestID] = Record(fingerprint: fingerprint, reply: encoded)
            }
            return encoded
        }
    }

    func rejectOversizedRequest() throws -> Data { try state.withLock { state in try reply(.failure(.messageTooLarge), id: nil, state: &state) } }

    private func reply(_ outcome: ConfigurationOutcome, id: UUID?, state: inout State) throws -> Data {
        state.sequence = try HelperReplySequence.successor(of: state.sequence)
        return try ConfigurationCodec.encodeReply(ConfigurationReply(requestID: id, serviceInstanceID: instanceID, sequence: state.sequence, outcome: outcome))
    }

    private func validateDeadline(_ request: ConfigurationRequest) throws {
        try request.deadline.validate(at: ContinuousInstant(bootSessionID: bootSessionID, continuousNanoseconds: try now()))
    }

    private func recoverID(_ data: Data) -> UUID? {
        guard data.count <= HelperProtocolLimits.maximumMessageBytes else { return nil }
        struct Identity: Decodable { let requestID: UUID }
        return (try? JSONDecoder().decode(Identity.self, from: data))?.requestID
    }
}
