import Foundation
import os
import WirePinCore
@testable import WirePin

enum HelperXPCFixtureIdentity {
    static func make() throws -> ExactCodeIdentity {
        try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "1", count: 40))
    }
}

/// This lower boundary replaces only Foundation IO. Tests deliver callbacks explicitly; real
/// callbacks may run concurrently on another queue, without inline reentry or an ordering guarantee.
final class ControlledHelperXPCChannel: HelperXPCChannel, Sendable {
    let requests = HelperTestMailbox<Data>()
    struct Snapshot {
        var operations: [String] = []
        var requirements: [String] = []
        var interfaceName: String?
        var sent: [Data] = []
        var invalidations = 0
        var uidReads = 0
        var hasHandlers = false
    }
    private struct State {
        var snapshot = Snapshot()
        var interruption: (@Sendable () -> Void)?
        var invalidation: (@Sendable () -> Void)?
        var reply: (@Sendable (Data) -> Void)?
        var error: (@Sendable (any Error) -> Void)?
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let uid: UInt32
    private let hasHealthProxy: Bool
    init(uid: UInt32 = 0, hasHealthProxy: Bool = true) { self.uid = uid; self.hasHealthProxy = hasHealthProxy }
    var snapshot: Snapshot { state.withLockUnchecked { $0.snapshot } }
    var effectiveUserIdentifier: UInt32 {
        state.withLockUnchecked { $0.snapshot.uidReads += 1 }
        return uid
    }
    func setRemoteInterface(_ interface: NSXPCInterface) {
        state.withLockUnchecked {
            $0.snapshot.operations.append("interface")
            $0.snapshot.interfaceName = NSStringFromProtocol(interface.protocol)
        }
    }
    func setCodeSigningRequirement(_ requirement: String) {
        state.withLockUnchecked {
            $0.snapshot.operations.append("requirement")
            $0.snapshot.requirements.append(requirement)
        }
    }
    func setHandlers(interruption: (@Sendable () -> Void)?, invalidation: (@Sendable () -> Void)?) {
        state.withLockUnchecked {
            if interruption != nil { $0.snapshot.operations.append("handlers") }
            $0.interruption = interruption
            $0.invalidation = invalidation
            $0.snapshot.hasHandlers = interruption != nil || invalidation != nil
        }
    }
    func activate() { state.withLockUnchecked { $0.snapshot.operations.append("activate") } }
    func remoteObjectProxy(errorHandler: @escaping @Sendable (any Error) -> Void) -> Any {
        state.withLockUnchecked { $0.error = errorHandler }
        return hasHealthProxy ? ControlledHealthProxy(owner: self) : NSObject()
    }
    fileprivate func send(_ data: Data, reply: @escaping @Sendable (Data) -> Void) {
        state.withLockUnchecked { $0.snapshot.sent.append(data); $0.reply = reply }
        requests.send(data)
    }
    func invalidate() { state.withLockUnchecked { $0.snapshot.invalidations += 1 } }
    func deliverReply(_ data: Data) { state.withLockUnchecked { $0.reply }?(data) }
    func deliverError(_ error: any Error) { state.withLockUnchecked { $0.error }?(error) }
    func interrupt() { state.withLockUnchecked { $0.interruption }?() }
    func becomeInvalid() { state.withLockUnchecked { $0.invalidation }?() }
}

private final class ControlledHealthProxy: NSObject, HelperXPCProtocol, Sendable {
    private let owner: ControlledHelperXPCChannel
    init(owner: ControlledHelperXPCChannel) { self.owner = owner }
    func configuration(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) { owner.send(request, reply: reply) }
    func health(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) { owner.send(request, reply: reply) }
    func logs(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) { owner.send(request, reply: reply) }
    func tunnel(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) { owner.send(request, reply: reply) }
}

final class HelperXPCBoundarySpy: Sendable {
    struct Configuration { let service: String; let options: NSXPCConnection.Options }
    private struct State { var configurations: [Configuration] = [] }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let channel: ControlledHelperXPCChannel
    init(channel: ControlledHelperXPCChannel) { self.channel = channel }
    var configurations: [Configuration] { state.withLockUnchecked { $0.configurations } }
    func build(service: String, options: NSXPCConnection.Options) -> any HelperXPCChannel {
        state.withLockUnchecked { $0.configurations.append(Configuration(service: service, options: options)) }
        return channel
    }
}
