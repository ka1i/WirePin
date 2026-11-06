import Foundation
import Synchronization
import os
import WirePinCore

/// Counts admission before any blocking binding read or queued health work.
final class HelperConnectionGate: Sendable {
    static let maximumConnections = 16
    static let maximumPendingHealthCalls = 16
    private enum HealthWork: Sendable {
        case request(Data)
        case oversized

        init(_ data: Data) {
            self = data.count <= HelperProtocolLimits.maximumMessageBytes ? .request(data) : .oversized
        }
    }
    private struct State {
        var stopped = false
        var connections: Set<UUID> = []
        var pendingHealth: Set<UUID> = []
    }
    private let state = Mutex(State())
    private let io = DispatchQueue(label: "com.ixayda.WirePin.helper.binding")
    private let binding: HelperTrustBinding
    private let loadBinding: @Sendable () throws -> HelperTrustBinding
    private let service: HealthService
    private let onRevoke: @Sendable () -> Void

    init(binding: HelperTrustBinding, loadBinding: @escaping @Sendable () throws -> HelperTrustBinding,
         service: HealthService, onRevoke: @escaping @Sendable () -> Void) {
        self.binding = binding
        self.loadBinding = loadBinding
        self.service = service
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
        return io.sync {
            guard verifyBinding(), isConnected(identifier) else { return nil }
            return identifier
        }
    }

    func disconnect(_ identifier: UUID) { state.withLock { _ = $0.connections.remove(identifier) } }

    func beginHealth(connection: UUID) -> Bool {
        state.withLock { state in
            guard !state.stopped, state.connections.contains(connection),
                  !state.pendingHealth.contains(connection),
                  state.pendingHealth.count < Self.maximumPendingHealthCalls else { return false }
            state.pendingHealth.insert(connection)
            return true
        }
    }

    private func finishHealth(connection: UUID) {
        state.withLock { _ = $0.pendingHealth.remove(connection) }
    }

    func enqueueHealth(connection: UUID, request: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let work = HealthWork(request)
        io.async { [self] in
            let response = verifiedHealth(connection: connection, work: work)
            finishHealth(connection: connection)
            completion(response)
        }
    }

    private func isConnected(_ identifier: UUID) -> Bool {
        state.withLock { !$0.stopped && $0.connections.contains(identifier) }
    }

    private func verifiedHealth(connection: UUID, work: HealthWork) -> Data? {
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
         service: HealthService, onStop: @escaping @Sendable () -> Void) throws {
        state = OSAllocatedUnfairLock(uncheckedState: State(listener: listener))
        requirement = try binding.app.requirementString()
        managedUID = binding.managedUID
        self.onStop = onStop
        super.init()
        let gate = HelperConnectionGate(binding: binding, loadBinding: loadBinding, service: service,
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
        connection.exportedObject = HelperHealthEndpoint(owner: self, identifier: identifier)
        connection.invalidationHandler = { [weak self] in self?.disconnect(identifier) }
        connection.interruptionHandler = { [weak self] in self?.close(identifier) }
        return state.withLockUnchecked { state in
            guard !state.stopped else { gate.disconnect(identifier); connection.invalidate(); return false }
            state.connections[identifier] = connection
            connection.activate()
            return true
        }
    }

    fileprivate func health(connection identifier: UUID, request: Data, reply: @escaping @Sendable (Data) -> Void) {
        let authorized = state.withLockUnchecked { state in
            guard !state.stopped, let connection = state.connections[identifier] else { return false }
            return connection.effectiveUserIdentifier == managedUID
        }
        let gate = state.withLockUnchecked { $0.gate! }
        guard authorized, gate.beginHealth(connection: identifier) else { close(identifier); return }
        gate.enqueueHealth(connection: identifier, request: request) { [weak self] response in
            guard let self else { return }
            guard let response else { self.close(identifier); return }
            let active = self.state.withLockUnchecked { !$0.stopped && $0.connections[identifier] != nil }
            if active { reply(response) }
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

private final class HelperHealthEndpoint: NSObject, HelperXPCProtocol, Sendable {
    private let owner: HelperListener
    private let identifier: UUID
    init(owner: HelperListener, identifier: UUID) { self.owner = owner; self.identifier = identifier }
    func health(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        owner.health(connection: identifier, request: request, reply: reply)
    }
}
