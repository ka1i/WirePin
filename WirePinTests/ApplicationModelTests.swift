import Foundation
import Testing
import Synchronization
import WirePinCore
@testable import WirePin

@MainActor
struct ApplicationModelTests {
    @Test func healthyAutomaticPollingKeepsStatusFreshWithoutRepeatingHealthChecks() async {
        let healthCalls = Mutex(0)
        let statusCalls = Mutex(0)
        let health = HelperHealthModel {
            healthCalls.withLock { $0 += 1 }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        let helper = HelperModel(health: health) { _ in throw HelperInstallError.authorizationCancelled }
        let model = ApplicationModel(helper: helper, perform: { _ in
            statusCalls.withLock { $0 += 1 }
            return .init(state: .inactive)
        })

        for _ in 0..<3 {
            await model.refreshHelperAutomatically()
            await model.refreshAutomatically()
        }

        #expect(healthCalls.withLock { $0 } == 1)
        #expect(statusCalls.withLock { $0 } == 3)
    }


    @Test func unavailableHelperStopsAutomaticStatusRequests() async {
        let clock = HealthCheckClock()
        let healthCalls = Mutex(0)
        let statusCalls = Mutex(0)
        let health = HelperHealthModel(now: { clock.now }) {
            healthCalls.withLock { $0 += 1 }
            throw HelperClientError.transportFailure
        }
        let helper = HelperModel(health: health) { _ in
            throw HelperInstallError.authorizationCancelled
        }
        let model = ApplicationModel(helper: helper, perform: { _ in
            statusCalls.withLock { $0 += 1 }
            return .init(state: .inactive)
        })

        for _ in 0..<8 {
            await model.refreshHelperAutomatically()
            await model.refreshAutomatically()
            clock.advance(by: .seconds(3))
        }

        #expect(healthCalls.withLock { $0 } == 4)
        #expect(statusCalls.withLock { $0 } == 0)
        #expect(model.tunnel.state == .unknown)
        #expect(model.statusObservation == .failed)
    }

    @Test func healthyRecheckRestoresAutomaticStatusMonitoring() async {
        let clock = HealthCheckClock()
        let available = Mutex(false)
        let statusCalls = Mutex(0)
        let health = HelperHealthModel(now: { clock.now }) {
            guard available.withLock({ $0 }) else { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        let helper = HelperModel(health: health) { _ in
            throw HelperInstallError.authorizationCancelled
        }
        let model = ApplicationModel(helper: helper, perform: { _ in
            statusCalls.withLock { $0 += 1 }
            return .init(state: .inactive)
        })
        for _ in 0..<4 {
            await model.refreshHelperAutomatically()
            await model.refreshAutomatically()
            clock.advance(by: .seconds(3))
        }
        #expect(statusCalls.withLock { $0 } == 0)
        available.withLock { $0 = true }
        await health.recheck()
        await model.refreshAutomatically()
        #expect(statusCalls.withLock { $0 } == 1)
        #expect(model.statusObservation == .received)
        #expect(model.tunnel.state == .inactive)
    }

    @Test func failedHealthCheckRejectsAnOlderPendingStatusReply() async throws {
        let clock = HealthCheckClock()
        let healthCalls = Mutex(0)
        let statuses = DeferredReply<TunnelSnapshot>()
        var replies = statuses.requests.makeAsyncIterator()
        let health = HelperHealthModel(now: { clock.now }) {
            guard healthCalls.withLock({ $0 += 1; return $0 }) == 1 else { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        let helper = HelperModel(health: health) { _ in
            throw HelperInstallError.authorizationCancelled
        }
        let model = ApplicationModel(helper: helper, perform: { _ in try await statuses.value() })
        let older = Task {
            await model.refreshHelperAutomatically()
            await model.refreshAutomatically()
        }
        let pending = try #require(await replies.next())
        clock.advance(by: .seconds(30))
        await model.refreshHelperAutomatically()
        await model.refreshAutomatically()
        pending.resume(returning: .init(state: .inactive))
        await older.value
        #expect(model.statusObservation == .failed)
        #expect(model.tunnel.state == .unknown)
    }

    @Test(arguments: [false, true])
    func failedManualCheckRejectsAnInFlightRefresh(recoversBeforeReply: Bool) async throws {
        let healthCalls = Mutex(0)
        let recovered = Mutex(false)
        let statuses = DeferredReply<TunnelSnapshot>()
        var statusReplies = statuses.requests.makeAsyncIterator()
        let health = HelperHealthModel {
            let first = healthCalls.withLock { $0 += 1; return $0 == 1 }
            guard first || recovered.withLock({ $0 }) else { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        let helper = HelperModel(health: health) { _ in
            throw HelperInstallError.authorizationCancelled
        }
        let model = ApplicationModel(helper: helper, perform: { _ in try await statuses.value() })
        let active = ActiveTunnel(name: try InterfaceName("wg0"), device: "utun7", revision: "revision", startedAt: .now)
        let refresh = Task { await model.refreshHelperAutomatically(); await model.refreshAutomatically() }
        let statusReply = try #require(await statusReplies.next())
        await health.recheck()
        if recoversBeforeReply { recovered.withLock { $0 = true }; await health.recheck() }
        statusReply.resume(returning: .init(active: active, state: .active))
        await refresh.value
        #expect(model.statusObservation == .failed)
        #expect(model.tunnel.state == .unknown)
    }

    @Test func anUnconfirmedReplyAfterConnectionIsNotTheInitialPlaceholder() async throws {
        let calls = Mutex(0)
        let active = ActiveTunnel(name: try InterfaceName("office"), device: "utun7", revision: "revision", startedAt: .now)
        let model = ApplicationModel(perform: { _ in
            let call = calls.withLock { $0 += 1; return $0 }
            return call == 1 ? .init(active: active, state: .active) : .init(state: .unknown)
        })
        #expect(StatusTone.tunnel(for: model.tunnel.state, observation: model.statusObservation,
            health: .responding) == .neutral)
        await model.refresh()
        #expect(StatusTone.tunnel(for: model.tunnel.state, observation: model.statusObservation,
            health: .responding) == .success)
        await model.refresh()
        #expect(model.message == nil)
        #expect(StatusTone.tunnel(for: model.tunnel.state, observation: model.statusObservation,
            health: .responding) == .warning)
    }

    @Test func exitRechecksTheHelperEvenWhenCachedStateIsInactive() async {
        let operations = Mutex<[TunnelOperation]>([])
        let model = ApplicationModel(perform: { operation in
            operations.withLock { $0.append(operation) }
            if operation == .stopForExit { throw HelperClientError.transportFailure }
            return .init(state: .inactive)
        })
        await model.refresh()
        #expect(await model.stopForExit() == false)
        #expect(operations.withLock { $0 } == [.status, .stopForExit])
    }

    @Test func newerRefreshWinsWhenStatusRepliesArriveOutOfOrder() async throws {
        let statuses = DeferredReply<TunnelSnapshot>()
        var replies = statuses.requests.makeAsyncIterator()
        let model = ApplicationModel(perform: { _ in try await statuses.value() })
        let older = Task { await model.refresh() }
        let first = try #require(await replies.next())
        let newer = Task { await model.refresh() }
        let second = try #require(await replies.next())
        second.resume(returning: .init(state: .inactive))
        await newer.value
        first.resume(returning: .init(state: .failed, failure: "old"))
        await older.value
        #expect(model.tunnel.state == .inactive)
        #expect(model.statusObservation == .received)
        #expect(model.message == nil)
    }

}
