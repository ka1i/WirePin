import Foundation
import WirePinCore

/// One non-replayed request per client, with a bounded response lifetime.
actor HelperRequestClient {
    private struct Pending {
        let id: UUID
        let connectionID: UUID
        let transport: any HelperTransport
        let continuation: CheckedContinuation<Data, any Error>
        let timeout: Task<Void, Never>
    }
    private let factory: HelperTransportFactory
    private var pending: Pending?

    init(factory: @escaping HelperTransportFactory) { self.factory = factory }

    static func live(method: HelperXPCTransport.Method) throws -> HelperRequestClient {
        guard let identifier = Bundle.main.bundleIdentifier else { throw HelperClientError.peerRejected }
        let installation = try HelperInstallation(appIdentifier: identifier)
        return try HelperRequestClient(factory: HelperXPCTransport.makeFactory(
            expectedHelper: ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: BuiltHelperIdentity.cdhash),
            serviceName: installation.serviceLabel, method: method))
    }

    func request(_ data: Data, id: UUID) async throws -> Data {
        guard pending == nil else { throw HelperClientError.busy }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    let connectionID = UUID()
                    let transport = try factory { [weak self] event in await self?.receive(event, connectionID: connectionID) }
                    let timeout = Task { @concurrent [weak self] in
                        do { try await Task.sleep(for: .seconds(35)); await self?.finish(.failure(HelperClientError.timedOut), id: id) }
                        catch { }
                    }
                    pending = Pending(id: id, connectionID: connectionID, transport: transport, continuation: continuation, timeout: timeout)
                    try transport.activate(); try transport.send(data, requestID: id)
                } catch { if pending != nil { finish(.failure(error), id: id) } else { continuation.resume(throwing: error) } }
            }
        } onCancel: { Task { @concurrent in await self.finish(.failure(CancellationError()), id: id) } }
    }

    private func receive(_ event: HelperTransportEvent, connectionID: UUID) {
        guard let pending, pending.connectionID == connectionID else { return }
        switch event {
        case .reply(let id, let data, let uid):
            guard id == pending.id else { return }
            finish(uid == 0 ? .success(data) : .failure(HelperClientError.peerRejected), id: id)
        case .fault(let id, let fault):
            guard id == nil || id == pending.id else { return }
            finish(.failure(fault == .peerRejected ? HelperClientError.peerRejected : HelperClientError.transportFailure), id: pending.id)
        }
    }
    private func finish(_ result: Result<Data, any Error>, id: UUID) {
        guard let current = pending, current.id == id else { return }
        pending = nil
        current.timeout.cancel(); current.transport.invalidate(); current.continuation.resume(with: result)
    }
}
