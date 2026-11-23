import Foundation
import WirePinCore

enum ConfigurationClientError: Error, Equatable, Sendable { case rejected(ConfigurationFailureCode) }

/// Configuration operations use one authenticated connection each and are never replayed.
/// A lost mutation reply remains uncertain until an explicit fresh read verifies the result.
actor HelperConfigurationClient {
    private struct Pending {
        let token: UUID
        let requestID: UUID
        let deadline: RequestDeadline
        let transport: any HelperTransport
        let timer: Task<Void, Never>
        let continuation: CheckedContinuation<ConfigurationOutcome, any Error>
    }
    private let clock: any HelperClientClock
    private let transportFactory: HelperTransportFactory
    private var pending: Pending?

    init(clock: any HelperClientClock, transportFactory: @escaping HelperTransportFactory) {
        self.clock = clock; self.transportFactory = transportFactory
    }

    init(expectedHelper: ExactCodeIdentity, serviceName: String) throws {
        clock = SystemHelperClientClock()
        transportFactory = try HelperXPCTransport.makeFactory(expectedHelper: expectedHelper, serviceName: serviceName, method: .configuration)
    }

    static func live() throws -> HelperConfigurationClient {
        guard let identifier = Bundle.main.bundleIdentifier else { throw HelperClientError.peerRejected }
        let installation = try HelperInstallation(appIdentifier: identifier)
        return try HelperConfigurationClient(expectedHelper: ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: BuiltHelperIdentity.cdhash), serviceName: installation.serviceLabel)
    }

    func list() async throws -> ConfigurationList {
        guard case .listed(let list) = try await perform(.list) else { throw HelperClientError.invalidReply }
        return list
    }

    func importConfiguration(_ source: Data, name: InterfaceName, displayName: ConfigurationDisplayName) async throws -> StoredConfiguration {
        guard case .imported(let record) = try await perform(.importConfiguration(name, source, displayName: displayName)),
              record.interfaceName == name, record.displayName == displayName,
              record.revision == ConfigurationRevision.digest(source) else { throw HelperClientError.invalidReply }
        return record
    }

    func details(_ name: InterfaceName) async throws -> ConfigurationDetails {
        guard case .details(let details) = try await perform(.details(name)),
              details.configuration.interfaceName == name else { throw HelperClientError.invalidReply }
        return details
    }

    func readSource(_ name: InterfaceName) async throws -> ConfigurationSource {
        guard case .source(let source) = try await perform(.readSource(name)),
              source.interfaceName == name else { throw HelperClientError.invalidReply }
        return source
    }

    func rename(_ name: InterfaceName, displayName: ConfigurationDisplayName, expectedRevision: String) async throws -> StoredConfiguration {
        guard case .renamed(let record) = try await perform(.rename(name, displayName: displayName, expectedRevision: expectedRevision)),
              record.interfaceName == name, record.displayName == displayName,
              record.revision == expectedRevision else { throw HelperClientError.invalidReply }
        return record
    }

    func save(_ name: InterfaceName, source: Data, expectedRevision: String) async throws -> StoredConfiguration {
        guard case .saved(let record) = try await perform(.save(name, source: source, expectedRevision: expectedRevision)),
              record.interfaceName == name, record.revision == ConfigurationRevision.digest(source) else { throw HelperClientError.invalidReply }
        return record
    }

    func delete(_ name: InterfaceName, expectedRevision: String) async throws {
        guard case .deleted(let deleted) = try await perform(.delete(name, expectedRevision: expectedRevision)),
              deleted == name else { throw HelperClientError.invalidReply }
    }

    private func perform(_ operation: ConfigurationOperation) async throws -> ConfigurationOutcome {
        try Task.checkCancellation()
        guard pending == nil else { throw HelperClientError.busy }
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                start(operation, token: token, continuation: continuation)
            }
        } onCancel: {
            Task { @concurrent in await self.cancel(token) }
        }
    }

    private func start(_ operation: ConfigurationOperation, token: UUID, continuation: CheckedContinuation<ConfigurationOutcome, any Error>) {
        do {
            let deadline = try RequestDeadline.after(nanoseconds: HelperProtocolLimits.maximumRequestNanoseconds, from: clock.now())
            let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: operation)
            let data = try ConfigurationCodec.encodeRequest(request)
            let responseDeadline = try deadline.responseDeadline()
            let transport = try transportFactory { [weak self] event in await self?.receive(event, token: token) }
            let clock = self.clock
            let timer = Task { @concurrent [weak self] in
                do { try await clock.sleep(until: responseDeadline); await self?.expired(token, clockFailed: false) }
                catch is CancellationError { }
                catch { await self?.expired(token, clockFailed: true) }
            }
            pending = Pending(token: token, requestID: request.requestID, deadline: responseDeadline, transport: transport, timer: timer, continuation: continuation)
            do { try transport.activate(); try transport.send(data, requestID: request.requestID) }
            catch { finish(.failure(error)) }
        } catch { continuation.resume(throwing: error) }
    }

    private func receive(_ event: HelperTransportEvent, token: UUID) {
        guard let pending, pending.token == token else { return }
        switch event {
        case .fault(let id, let fault):
            guard id == nil || id == pending.requestID else { return }
            let error: HelperClientError = switch fault {
            case .peerRejected: .peerRejected
            case .connectionInterrupted: .connectionInterrupted
            case .connectionInvalidated: .connectionInvalidated
            case .transportFailure: .transportFailure
            case .oversizedReply: .invalidReply
            }
            finish(.failure(error))
        case .reply(let id, let data, let uid):
            guard id == pending.requestID else { return }
            guard uid == 0 else { finish(.failure(HelperClientError.peerRejected)); return }
            do {
                let instant = try clock.now()
                guard instant.bootSessionID == pending.deadline.bootSessionID else { throw HelperClientError.clockFailure }
                guard instant.continuousNanoseconds < pending.deadline.continuousNanoseconds else { throw HelperClientError.timedOut }
                let reply = try ConfigurationCodec.decodeReply(data)
                guard reply.requestID == id, reply.sequence > 0 else { throw HelperClientError.invalidReply }
                if case .failure(let code) = reply.outcome { finish(.failure(ConfigurationClientError.rejected(code))) }
                else { finish(.success(reply.outcome)) }
            } catch let error as HelperClientError { finish(.failure(error)) }
            catch { finish(.failure(HelperClientError.invalidReply)) }
        }
    }

    private func cancel(_ token: UUID) {
        guard pending?.token == token else { return }
        finish(.failure(CancellationError()))
    }
    private func expired(_ token: UUID, clockFailed: Bool) {
        guard pending?.token == token else { return }
        finish(.failure(clockFailed ? HelperClientError.clockFailure : HelperClientError.timedOut))
    }
    private func finish(_ result: Result<ConfigurationOutcome, any Error>) {
        guard let request = pending else { return }
        pending = nil
        request.timer.cancel()
        request.transport.invalidate()
        request.continuation.resume(with: result)
    }
}
