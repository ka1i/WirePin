import Foundation
import Synchronization
import WirePinCore

/// A single worker owns network mutations; cancellation never waits on that worker.
final class TunnelService: Sendable {
    struct Environment: Sendable {
        let load: @Sendable () throws -> TunnelSnapshot
        let save: @Sendable (TunnelSnapshot) throws -> Void
        let source: @Sendable (InterfaceName) throws -> Data
        let start: @Sendable (InterfaceName, Data, @Sendable () -> Bool) throws -> String
        let stop: @Sendable (ActiveTunnel) throws -> Void
        let running: @Sendable (ActiveTunnel) throws -> Bool
        var discover: (@Sendable () throws -> [ActiveTunnel])?
        var statistics: @Sendable (ActiveTunnel) throws -> TunnelStatistics? = { _ in nil }
        var executionRevision: @Sendable (Data) throws -> String = { ConfigurationRevision.digest($0) }
        var now: @Sendable () -> Date = { Date() }
        var record: @Sendable (LogEvent, InterfaceName?, LogAction?) -> Void = { _, _, _ in }
    }
    private struct State {
        var snapshot: TunnelSnapshot
        var cancellation = false
        var accepted: [UUID: TunnelOperation] = [:]
        var order: [UUID] = []
        var maintenance = false
        var closedSessions: [UUID: Date] = [:]
    }
    private let state: Mutex<State>
    private let environment: Environment
    private let worker = DispatchQueue(label: "com.ixayda.WirePin.tunnels")
    private let finished = DispatchGroup()

    init(environment: Environment) {
        self.environment = environment
        var initial = (try? environment.load()) ?? TunnelSnapshot(state: .unknown, failure: "运行记录无法读取，请检查助手诊断。")
        initial.operationID = nil
        if initial.state != .failed { initial.target = nil }
        if let active = initial.active {
            do {
                if try environment.running(active) {
                    initial.state = .active
                    initial.active = active.observed(at: environment.now())
                } else {
                    initial.accumulatedSeconds[active.name.value, default: 0] += max(0, (active.lastObservedAt ?? active.startedAt).timeIntervalSince(active.startedAt))
                    initial.state = .inactive; initial.active = nil
                }
                try environment.save(initial)
            }
            catch { initial.state = .unknown }
        }
        if initial.state != .unknown {
            do {
                let discovered = try environment.discover?() ?? []
                if initial.active == nil { initial.active = discovered.first }
                let names = Set(discovered.map(\.name) + [initial.active?.name].compactMap { $0 })
                if names.count > 1 {
                    initial.state = .unknown
                    initial.failure = "发现多个运行中的受管接口，请先断开后重试。"
                } else if initial.active != nil { initial.state = .active }
                try environment.save(initial)
            } catch { initial.state = .unknown }
        }
        state = Mutex(State(snapshot: initial))
    }

    func snapshot() -> TunnelSnapshot { state.withLock { $0.snapshot } }

    func handle(_ data: Data) throws -> Data {
        let request = try TunnelCodec.decode(TunnelRequest.self, from: data)
        let outcome: TunnelOutcome
        do {
            guard request.version == .current else { throw TunnelFailure.invalidRequest }
            try request.deadline.validate(at: ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(), continuousNanoseconds: SystemContinuousClock.continuousNanoseconds()))
            if request.operation == .statistics {
                outcome = try worker.sync { .statistics(try snapshot().active.flatMap { try environment.statistics($0) }) }
            } else {
                outcome = .snapshot(try submit(request.operation, requestID: request.requestID, clientSessionID: request.clientSessionID) {
                    try request.deadline.validate(at: ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(), continuousNanoseconds: SystemContinuousClock.continuousNanoseconds()))
                })
            }
        } catch let failure as TunnelFailure { outcome = .failure(failure) }
        catch { outcome = .failure(.invalidRequest) }
        return try TunnelCodec.encode(TunnelReply(requestID: request.requestID, outcome: outcome))
    }

    func submit(_ operation: TunnelOperation, requestID: UUID, clientSessionID: UUID? = nil,
                validateRequest: () throws -> Void = {}) throws -> TunnelSnapshot {
        if operation == .status { return try reconcile() }
        if case .cancel(let identifier) = operation {
            return state.withLock { value in
                if value.snapshot.operationID == identifier { value.cancellation = true }
                return value.snapshot
            }
        }
        if operation == .stopForExit {
            if let clientSessionID { state.withLock { $0.closedSessions[clientSessionID] = environment.now() } }
            try stopAll(); return snapshot()
        }
        guard !state.withLock({ $0.maintenance }) else { throw TunnelFailure.busy }
        _ = try reconcile()
        let accepted = try state.withLock { value -> Bool in
            // Reconciliation can block behind the worker; admission needs a fresh deadline check.
            try validateRequest()
            // Requests expire after 30 seconds. Keep exited sessions beyond that window to reject delayed connects.
            value.closedSessions = value.closedSessions.filter { environment.now().timeIntervalSince($0.value) < 60 }
            if let clientSessionID, value.closedSessions[clientSessionID] != nil { throw TunnelFailure.unconfirmed }
            if let old = value.accepted[requestID] {
                guard old == operation else { throw TunnelFailure.invalidRequest }
                return false
            }
            guard value.snapshot.operationID == nil else { throw TunnelFailure.busy }
            guard !value.maintenance else { throw TunnelFailure.busy }
            if case .connect = operation, value.snapshot.state == .unknown { throw TunnelFailure.unconfirmed }
            if case .disconnect(let name) = operation,
               value.snapshot.state == .unknown, value.snapshot.active?.name != name {
                throw TunnelFailure.unconfirmed
            }
            value.accepted[requestID] = operation; value.order.append(requestID)
            if value.order.count > 128 { value.accepted.removeValue(forKey: value.order.removeFirst()) }
            value.cancellation = false; value.snapshot.failure = nil; value.snapshot.operationID = requestID
            switch operation {
            case .connect(let name): value.snapshot.target = name; value.snapshot.state = value.snapshot.active == nil ? .connecting : .switching
            case .disconnect(let name): value.snapshot.target = name; value.snapshot.state = .disconnecting
            default: throw TunnelFailure.invalidRequest
            }
            finished.enter()
            return true
        }
        if accepted {
            worker.async { [self] in
                defer { finished.leave() }
                perform(operation)
            }
        }
        return snapshot()
    }

    func stopAll() throws {
        try state.withLock { value in
            guard !value.maintenance else { throw TunnelFailure.busy }
            value.maintenance = true; value.cancellation = true
        }
        defer { state.withLock { $0.maintenance = false } }
        guard finished.wait(timeout: .now() + 20) == .success else { throw TunnelFailure.unconfirmed }
        try worker.sync {
            let discovered = try environment.discover?() ?? []
            let active = snapshot().active
            if active == nil, discovered.isEmpty, snapshot().state == .unknown, environment.discover == nil { throw TunnelFailure.unconfirmed }
            var stopped = Set<InterfaceName>()
            for target in [active].compactMap({ $0 }) + discovered where stopped.insert(target.name).inserted {
                try stopAndRecord(target)
            }
            guard try (environment.discover?() ?? []).isEmpty, snapshot().active == nil else { throw TunnelFailure.unconfirmed }
            state.withLock { $0.snapshot.state = .inactive; $0.snapshot.failure = nil }
            try environment.save(snapshot())
        }
    }

    func deleteConfiguration(_ name: InterfaceName, body: @Sendable () throws -> Void) throws {
        try state.withLock { value in
            guard !value.maintenance, value.snapshot.operationID == nil else { throw TunnelFailure.busy }
            value.maintenance = true
        }
        defer { state.withLock { $0.maintenance = false } }
        try worker.sync {
            let discovered = try environment.discover?() ?? []
            if let active = snapshot().active, active.name == name { try stopAndRecord(active) }
            else if let active = discovered.first(where: { $0.name == name }) { try stopAndRecord(active) }
            guard snapshot().state != .unknown else { throw TunnelFailure.unconfirmed }
            let previous = snapshot()
            _ = state.withLock { $0.snapshot.accumulatedSeconds.removeValue(forKey: name.value) }
            do { try environment.save(snapshot()) }
            catch {
                state.withLock { $0.snapshot = previous }
                throw ConfigurationFailureCode.unconfirmed
            }
            // Persist the reset first so a removed configuration cannot leave time for a later import.
            do { try body() }
            catch {
                // Only the store's explicit post-unlink failure can mean the file was removed.
                if !(error is ConfigurationDeletionUnconfirmed) {
                    state.withLock { $0.snapshot = previous }
                    do { try environment.save(previous) }
                    catch { throw ConfigurationFailureCode.unconfirmed }
                }
                throw error
            }
        }
    }

    private func reconcile() throws -> TunnelSnapshot {
        guard snapshot().operationID == nil else { return snapshot() }
        return worker.sync {
            guard snapshot().operationID == nil else { return snapshot() }
            do {
                let discovered = try environment.discover?() ?? []
                if snapshot().active == nil, environment.discover != nil,
                   snapshot().state != .failed || !discovered.isEmpty {
                    state.withLock {
                        $0.snapshot.active = discovered.first
                        $0.snapshot.state = discovered.isEmpty ? .inactive : .active
                        $0.snapshot.failure = nil
                    }
                }
                let names = Set(discovered.map(\.name) + [snapshot().active?.name].compactMap { $0 })
                if names.count > 1 {
                    state.withLock { $0.snapshot.state = .unknown; $0.snapshot.failure = "发现多个运行中的受管接口，请先断开后重试。" }
                    return snapshot()
                }
                guard let active = snapshot().active else { return snapshot() }
                if try !environment.running(active) {
                    try settle(active, through: active.lastObservedAt ?? active.startedAt)
                }
                else {
                    state.withLock { $0.snapshot.state = .active; $0.snapshot.active = active.observed(at: environment.now()) }
                    try environment.save(snapshot())
                }
            } catch { state.withLock { $0.snapshot.state = .unknown } }
            return snapshot()
        }
    }

    private func perform(_ operation: TunnelOperation) {
        var attempted: ActiveTunnel?
        let name: InterfaceName?
        let action: LogAction?
        switch operation {
        case .connect(let target): name = target; action = .connect
        case .disconnect(let target): name = target; action = .disconnect
        default: name = nil; action = nil
        }
        var result: LogEvent? = .operationFailed
        do {
            switch operation {
            case .connect(let name):
                environment.record(.connecting, name, action)
                let source = try environment.source(name)
                let executionRevision = try environment.executionRevision(source)
                let cancelled: @Sendable () -> Bool = { [self] in state.withLock { $0.cancellation } }
                guard !cancelled() else { throw CancellationError() }
                result = .connected
                if let active = snapshot().active {
                    if active.name == name, try environment.running(active) { break }
                    try stopAndRecord(active)
                }
                guard !cancelled() else { throw CancellationError() }
                // Persist ownership before wg-quick can create an interface, so a daemon restart can recover it.
                let now = environment.now()
                let anchor = ActiveTunnel(name: name, device: "", revision: ConfigurationRevision.digest(source), startedAt: now,
                                          executionRevision: executionRevision, lastObservedAt: now)
                attempted = anchor
                state.withLock { $0.snapshot.active = anchor }
                try environment.save(snapshot())
                let device = try environment.start(name, source, cancelled)
                let active = ActiveTunnel(name: name, device: device, revision: anchor.revision, startedAt: anchor.startedAt,
                                          executionRevision: anchor.executionRevision, lastObservedAt: environment.now())
                attempted = active
                state.withLock { $0.snapshot.active = active }
                try environment.save(snapshot())
                guard !cancelled() else { throw CancellationError() }
                guard try environment.running(active) else { throw TunnelFailure.unconfirmed }
            case .disconnect(let name):
                if let active = snapshot().active, active.name == name {
                    environment.record(.disconnecting, name, action)
                    try stop(active)
                    result = .disconnected
                } else {
                    result = nil
                }
            default: throw TunnelFailure.invalidRequest
            }
            state.withLock { value in
                value.snapshot.state = value.snapshot.active == nil ? .inactive : .active
                value.snapshot.failure = nil
            }
        } catch {
            var cleanupFailed = false
            if case TunnelStartFailure.cleanupIncomplete(let active) = error {
                state.withLock { $0.snapshot.active = active }
                cleanupFailed = true
            }
            if let attempted {
                do { try stop(attempted) } catch { cleanupFailed = true }
            }
            state.withLock { value in
                value.snapshot.state = cleanupFailed || value.snapshot.active != nil ? .unknown : (error is CancellationError ? .inactive : .failed)
                value.snapshot.failure = error is CancellationError && !cleanupFailed ? nil : "操作未完成，请重新检测实际接口状态。"
            }
            result = snapshot().state == .unknown ? .stateUnconfirmed : (error is CancellationError ? .cancelled : .operationFailed)
        }
        state.withLock {
            $0.snapshot.operationID = nil
            if $0.snapshot.state != .failed { $0.snapshot.target = nil }
        }
        do { try environment.save(snapshot()) }
        catch {
            state.withLock { $0.snapshot.state = .unknown; $0.snapshot.failure = "运行记录未能保存，请重新检测。" }
            result = .stateUnconfirmed
        }
        if let result { environment.record(result, name, action) }
    }

    private func stop(_ active: ActiveTunnel) throws {
        var stopError: (any Error)?
        do { try environment.stop(active) } catch { stopError = error }
        guard try !environment.running(active) else { throw stopError ?? TunnelFailure.unconfirmed }
        try settle(active, through: environment.now())
    }

    private func stopAndRecord(_ active: ActiveTunnel) throws {
        environment.record(.disconnecting, active.name, .disconnect)
        do {
            try stop(active)
            environment.record(.disconnected, active.name, .disconnect)
        } catch {
            environment.record(.stateUnconfirmed, active.name, .disconnect)
            throw error
        }
    }

    private func settle(_ active: ActiveTunnel, through end: Date) throws {
        let value = state.withLock { value -> TunnelSnapshot in
            if value.snapshot.active == active {
                value.snapshot.accumulatedSeconds[active.name.value, default: 0] += max(0, end.timeIntervalSince(active.startedAt))
                value.snapshot.active = nil; value.snapshot.state = .inactive
            }
            return value.snapshot
        }
        try environment.save(value)
    }
}
