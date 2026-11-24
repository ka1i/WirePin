import Foundation
import Synchronization
import os
import WirePinCore

/// Counts admission before any blocking binding read or queued requests.
final class HelperConnectionGate: Sendable {
    static let maximumConnections = 16
    static let maximumPendingRequests = 16
    private enum RequestData: Sendable {
        case request(Data)
        case oversized

        init(_ data: Data) {
            self = data.count <= HelperProtocolLimits.maximumMessageBytes ? .request(data) : .oversized
        }
    }
    private struct State {
        var stopped = false
        var connections: Set<UUID> = []
        var pendingRequests: Set<UUID> = []
    }
    private let state = Mutex(State())
    private let io = DispatchQueue(label: "com.ixayda.WirePin.helper.requests")
    private let tunnelRequests = DispatchQueue(label: "com.ixayda.WirePin.helper.tunnel-requests", attributes: .concurrent)
    private let binding: HelperTrustBinding
    private let loadBinding: @Sendable () throws -> HelperTrustBinding
    private let service: HealthService
    private let configurationService: ConfigurationService
    private let tunnelService: TunnelService?
    private let journal: HelperEventJournal?
    private let onRevoke: @Sendable () -> Void

    init(binding: HelperTrustBinding, loadBinding: @escaping @Sendable () throws -> HelperTrustBinding,
         service: HealthService, configurationService: ConfigurationService, tunnelService: TunnelService? = nil, journal: HelperEventJournal? = nil, onRevoke: @escaping @Sendable () -> Void) {
        self.binding = binding
        self.loadBinding = loadBinding
        self.service = service
        self.configurationService = configurationService
        self.tunnelService = tunnelService
        self.journal = journal
        self.onRevoke = onRevoke
    }

    func admit(effectiveUID: UInt32) -> UUID? {
        guard effectiveUID == binding.managedUID else { return nil }
        let identifier = UUID()
        let reserved = state.withLock { state in
            guard !state.stopped, state.connections.count < Self.maximumConnections else { return false }
            state.connections.insert(identifier)
            return true
        }
        guard reserved else { return nil }
        // Admission must not wait behind a long configuration read or runtime sample.
        guard verifyBinding(), isConnected(identifier) else { return nil }
        return identifier
    }

    func disconnect(_ identifier: UUID) { state.withLock { _ = $0.connections.remove(identifier) } }

    func beginRequest(connection: UUID) -> Bool {
        state.withLock { state in
            guard !state.stopped, state.connections.contains(connection),
                  !state.pendingRequests.contains(connection),
                  state.pendingRequests.count < Self.maximumPendingRequests else { return false }
            state.pendingRequests.insert(connection)
            return true
        }
    }

    private func finishRequest(connection: UUID) {
        state.withLock { _ = $0.pendingRequests.remove(connection) }
    }

    func enqueueHealth(connection: UUID, request: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let work = RequestData(request)
        io.async { [self] in
            let response = verifiedHealth(connection: connection, work: work)
            finishRequest(connection: connection)
            completion(response)
        }
    }

    func enqueueConfiguration(connection: UUID, request: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let work = RequestData(request)
        io.async { [self] in
            guard isConnected(connection), verifyBinding(), isConnected(connection) else {
                finishRequest(connection: connection); completion(nil); return
            }
            do {
                let response: Data
                switch work {
                case .request(let data):
                    response = try configurationService.handle(data) { [self] in
                        guard isConnected(connection), verifyBinding(), isConnected(connection) else {
                            throw ConfigurationFailureCode.unauthorized
                        }
                    }
                case .oversized: response = try configurationService.rejectOversizedRequest()
                }
                finishRequest(connection: connection)
                completion(response)
            } catch { disconnect(connection); finishRequest(connection: connection); completion(nil) }
        }
    }

    func enqueueTunnel(connection: UUID, request: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let work = RequestData(request)
        tunnelRequests.async { [self] in
            defer { finishRequest(connection: connection) }
            guard isConnected(connection), verifyBinding(), let tunnelService, case .request(let data) = work else { completion(nil); return }
            completion(try? tunnelService.handle(data))
        }
    }

    func enqueueLogs(connection: UUID, request: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let work = RequestData(request)
        io.async { [self] in
            defer { finishRequest(connection: connection) }
            guard isConnected(connection), verifyBinding(), let journal, case .request(let data) = work else { completion(nil); return }
            completion(try? journal.handle(data))
        }
    }

    private func isConnected(_ identifier: UUID) -> Bool {
        state.withLock { !$0.stopped && $0.connections.contains(identifier) }
    }

    private func verifiedHealth(connection: UUID, work: RequestData) -> Data? {
        guard isConnected(connection), verifyBinding(), isConnected(connection) else { return nil }
        do {
            switch work {
            case .request(let request): return try service.handle(request)
            case .oversized: return try service.rejectOversizedRequest()
            }
        }
        catch { disconnect(connection); return nil }
    }

    private func verifyBinding() -> Bool {
        do {
            guard try loadBinding() == binding else { revoke(); return false }
            return true
        } catch { revoke(); return false }
    }

    private func revoke() {
        let shouldNotify = state.withLock { state in
            guard !state.stopped else { return false }
            state.stopped = true
            state.connections.removeAll()
            return true
        }
        if shouldNotify { onRevoke() }
    }
}

/// Foundation shares connection references with its delegate, so they cannot be transferred
/// into Mutex's exclusive `sending` region. This allocated lock owns all our access to those
/// references; synchronous cleanup may detach references after removing them from the table.
/// No Foundation object crosses a dispatch/task boundary; queued work carries IDs/data only.
final class HelperListener: NSObject, NSXPCListenerDelegate, Sendable {
    private struct State {
        var listener: NSXPCListener?
        var gate: HelperConnectionGate?
        var connections: [UUID: NSXPCConnection] = [:]
        var stopped = false
    }
    private let state: OSAllocatedUnfairLock<State>
    private let requirement: String
    private let managedUID: UInt32
    private let onStop: @Sendable () -> Void

    init(listener: NSXPCListener, binding: HelperTrustBinding,
         loadBinding: @escaping @Sendable () throws -> HelperTrustBinding,
         service: HealthService, configurationService: ConfigurationService, tunnelService: TunnelService? = nil, journal: HelperEventJournal? = nil, onStop: @escaping @Sendable () -> Void) throws {
        state = OSAllocatedUnfairLock(uncheckedState: State(listener: listener))
        requirement = try binding.app.requirementString()
        managedUID = binding.managedUID
        self.onStop = onStop
        super.init()
        let gate = HelperConnectionGate(binding: binding, loadBinding: loadBinding, service: service, configurationService: configurationService, tunnelService: tunnelService, journal: journal,
                                        onRevoke: { [weak self] in self?.stop() })
        state.withLockUnchecked { $0.gate = gate }
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = self
    }

    func activate() { state.withLockUnchecked { $0.listener?.activate() } }

    func stop() {
        let detached = state.withLockUnchecked { state -> (NSXPCListener?, [NSXPCConnection])? in
            guard !state.stopped else { return nil }
            state.stopped = true
            let detached = (state.listener, Array(state.connections.values))
            state.connections.removeAll()
            return detached
        }
        guard let detached else { return }
        detached.0?.invalidate()
        for connection in detached.1 { connection.invalidate() }
        onStop()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let gate = state.withLockUnchecked { $0.gate! }
        guard let identifier = gate.admit(effectiveUID: connection.effectiveUserIdentifier) else {
            connection.invalidate()
            return false
        }
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: HelperXPCProtocol.self)
        connection.exportedObject = HelperEndpoint(owner: self, identifier: identifier)
        connection.invalidationHandler = { [weak self] in self?.disconnect(identifier) }
        connection.interruptionHandler = { [weak self] in self?.close(identifier) }
        return state.withLockUnchecked { state in
            guard !state.stopped else { gate.disconnect(identifier); connection.invalidate(); return false }
            state.connections[identifier] = connection
            connection.activate()
            return true
        }
    }

    fileprivate enum Method { case health, configuration, tunnel, logs }
    fileprivate func handle(connection identifier: UUID, request: Data, method: Method, reply: @escaping @Sendable (Data) -> Void) {
        let authorized = state.withLockUnchecked { state in
            guard !state.stopped, let connection = state.connections[identifier] else { return false }
            return connection.effectiveUserIdentifier == managedUID
        }
        let gate = state.withLockUnchecked { $0.gate! }
        guard authorized, gate.beginRequest(connection: identifier) else { close(identifier); return }
        let completion: @Sendable (Data?) -> Void = { [weak self] response in
            guard let self else { return }
            guard let response else { self.close(identifier); return }
            let active = self.state.withLockUnchecked { !$0.stopped && $0.connections[identifier] != nil }
            if active { reply(response) }
        }
        switch method {
        case .configuration: gate.enqueueConfiguration(connection: identifier, request: request, completion: completion)
        case .health: gate.enqueueHealth(connection: identifier, request: request, completion: completion)
        case .tunnel: gate.enqueueTunnel(connection: identifier, request: request, completion: completion)
        case .logs: gate.enqueueLogs(connection: identifier, request: request, completion: completion)
        }
    }

    private func close(_ identifier: UUID) {
        let connection = state.withLockUnchecked { state in
            state.gate?.disconnect(identifier)
            return state.connections.removeValue(forKey: identifier)
        }
        connection?.invalidate()
    }

    private func disconnect(_ identifier: UUID) {
        state.withLockUnchecked { state in
            state.connections.removeValue(forKey: identifier)
            state.gate?.disconnect(identifier)
        }
    }
}

private final class HelperEndpoint: NSObject, HelperXPCProtocol, Sendable {
    private let owner: HelperListener
    private let identifier: UUID
    init(owner: HelperListener, identifier: UUID) { self.owner = owner; self.identifier = identifier }
    func configuration(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        owner.handle(connection: identifier, request: request, method: .configuration, reply: reply)
    }
    func health(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        owner.handle(connection: identifier, request: request, method: .health, reply: reply)
    }
    func logs(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        owner.handle(connection: identifier, request: request, method: .logs, reply: reply)
    }
    func tunnel(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        owner.handle(connection: identifier, request: request, method: .tunnel, reply: reply)
    }
}
