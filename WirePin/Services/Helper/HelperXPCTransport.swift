import Foundation
import os
import WirePinCore

/// The adapter alone owns a channel. Implementations must not synchronously reenter callbacks
/// on the initiating call stack. Callbacks may arrive concurrently on other queues and in any order.
/// This boundary carries helper IO; peer authentication and wire decoding remain explicit.
protocol HelperXPCChannel: AnyObject {
    var effectiveUserIdentifier: UInt32 { get }
    func setRemoteInterface(_ interface: NSXPCInterface)
    func setCodeSigningRequirement(_ requirement: String)
    func setHandlers(interruption: (@Sendable () -> Void)?, invalidation: (@Sendable () -> Void)?)
    func activate()
    func remoteObjectProxy(errorHandler: @escaping @Sendable (any Error) -> Void) -> Any
    func invalidate()
}

typealias HelperXPCChannelBuilder = @Sendable (
    _ service: String, _ options: NSXPCConnection.Options
) -> any HelperXPCChannel

/// One owner represents exactly one connection generation. All Foundation references and IO,
/// including proxy use, UID sampling and cleanup, stay inside this lock. Foundation retains
/// callbacks outside Swift's exclusive sending regions, hence the lock's unchecked storage.
/// Handlers capture this owner weakly. Only fixed faults or root, bounded replies enter Tasks.
final class HelperXPCTransport: HelperTransport, Sendable {
    enum Method: Sendable { case health, configuration, tunnel, logs }
    private let method: Method
    private struct State {
        var channel: (any HelperXPCChannel)?
        var active = false
    }
    private let state: OSAllocatedUnfairLock<State>
    private let sink: @Sendable (HelperTransportEvent) async -> Void

    /// Compile trusted policy before any Foundation setter (which can raise an ObjC exception
    /// for malformed syntax). Creation is lazy: neither this factory nor the client init connects.
    static func makeFactory(expectedHelper: ExactCodeIdentity,
                            serviceName: String = HelperServiceIdentity.machServiceName,
                            method: Method = .health,
                            makeChannel: @escaping HelperXPCChannelBuilder = { service, options in
                                FoundationHelperXPCChannel(service: service, options: options)
                            }) throws -> HelperTransportFactory {
        guard expectedHelper.signingIdentifier == HelperServiceIdentity.helperIdentifier else {
            throw HelperClientError.peerRejected
        }
        let requirement = try expectedHelper.requirementString()
        return { sink in
            return HelperXPCTransport(requirement: requirement, serviceName: serviceName, method: method, makeChannel: makeChannel, sink: sink)
        }
    }

    private init(requirement: String, serviceName: String, method: Method, makeChannel: HelperXPCChannelBuilder,
                 sink: @escaping @Sendable (HelperTransportEvent) async -> Void) {
        state = OSAllocatedUnfairLock(uncheckedState: State())
        self.sink = sink
        self.method = method
        state.withLockUnchecked { state in
            let channel = makeChannel(serviceName, .privileged)
            state.channel = channel
            channel.setRemoteInterface(NSXPCInterface(with: HelperXPCProtocol.self))
            channel.setCodeSigningRequirement(requirement)
            channel.setHandlers(
                interruption: { [weak self] in self?.connectionFault(.connectionInterrupted) },
                invalidation: { [weak self] in self?.connectionFault(.connectionInvalidated) })
        }
    }

    func activate() throws {
        try state.withLockUnchecked { state in
            guard let channel = state.channel else { throw HelperClientError.transportFailure }
            guard !state.active else { return }
            channel.activate()
            state.active = true
        }
    }

    func send(_ data: Data, requestID: UUID) throws {
        try state.withLockUnchecked { state in
            guard state.active, let channel = state.channel else { throw HelperClientError.transportFailure }
            let proxy = channel.remoteObjectProxy { [weak self] _ in
                self?.requestFault(requestID: requestID, .transportFailure)
            }
            guard let health = proxy as? any HelperXPCProtocol else { throw HelperClientError.transportFailure }
            let reply: @Sendable (Data) -> Void = { [weak self] data in self?.reply(data, requestID: requestID) }
            switch method {
            case .health: health.health(data, withReply: reply)
            case .configuration: health.configuration(data, withReply: reply)
            case .tunnel: health.tunnel(data, withReply: reply)
            case .logs: health.logs(data, withReply: reply)
            }
        }
    }

    func invalidate() {
        state.withLockUnchecked { state in
            guard let channel = state.channel else { return }
            state.channel = nil
            state.active = false
            channel.setHandlers(interruption: nil, invalidation: nil)
            channel.invalidate()
        }
    }

    deinit { invalidate() }

    private func reply(_ data: Data, requestID: UUID) {
        let event: HelperTransportEvent? = state.withLockUnchecked { state in
            guard let channel = state.channel else { return nil }
            let uid = channel.effectiveUserIdentifier
            guard uid == 0 else { return .fault(requestID: requestID, .peerRejected) }
            guard data.count <= HelperProtocolLimits.maximumMessageBytes else { return .fault(requestID: requestID, .oversizedReply) }
            return .reply(requestID: requestID, data: data, effectiveUID: uid)
        }
        if let event { emit(event) }
    }

    private func requestFault(requestID: UUID, _ fault: HelperTransportFault) {
        let live = state.withLockUnchecked { $0.channel != nil }
        if live { emit(.fault(requestID: requestID, fault)) }
    }

    private func connectionFault(_ fault: HelperTransportFault) {
        let live = state.withLockUnchecked { $0.channel != nil }
        if live { emit(.fault(requestID: nil, fault)) }
    }

    private func emit(_ event: HelperTransportEvent) {
        let sink = self.sink
        Task { @concurrent in await sink(event) }
    }
}

/// Non-Sendable by design: its only owner accesses it through HelperXPCTransport's lock.
private final class FoundationHelperXPCChannel: HelperXPCChannel {
    private let connection: NSXPCConnection
    init(service: String, options: NSXPCConnection.Options) {
        connection = NSXPCConnection(machServiceName: service, options: options)
    }
    var effectiveUserIdentifier: UInt32 { connection.effectiveUserIdentifier }
    func setRemoteInterface(_ interface: NSXPCInterface) { connection.remoteObjectInterface = interface }
    func setCodeSigningRequirement(_ requirement: String) { connection.setCodeSigningRequirement(requirement) }
    func setHandlers(interruption: (@Sendable () -> Void)?, invalidation: (@Sendable () -> Void)?) {
        connection.interruptionHandler = interruption
        connection.invalidationHandler = invalidation
    }
    func activate() { connection.activate() }
    func remoteObjectProxy(errorHandler: @escaping @Sendable (any Error) -> Void) -> Any {
        connection.remoteObjectProxyWithErrorHandler(errorHandler)
    }
    func invalidate() { connection.invalidate() }
}
