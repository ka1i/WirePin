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
        }, sample: { nil }, record: { _, _, _ in })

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
        }, sample: { nil }, record: { _, _, _ in })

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

    @Test func slowHealthCheckDoesNotPauseStatusOrTrafficSampling() async throws {
        let clock = HealthCheckClock()
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        let health = HelperHealthModel(now: { clock.now }) { try await replies.value() }
        let helper = HelperModel(health: health) { _ in throw HelperInstallError.authorizationCancelled }
        let statusCalls = Mutex(0)
        let sampleCalls = Mutex(0)
        let name = try InterfaceName("wg0")
        let active = ActiveTunnel(name: name, device: "utun7", revision: "revision", startedAt: .distantPast)
        let statistics = try TunnelStatistics(name: name, dump: "private\tpublic\t51820\t0\n")
        let model = ApplicationModel(helper: helper, perform: { _ in
            statusCalls.withLock { $0 += 1 }
            return .init(active: active, state: .active)
        }, sample: {
            sampleCalls.withLock { $0 += 1 }
            return statistics
        }, record: { _, _, _ in })
        let observation = HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
            observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        let initial = Task { await model.refreshHelperAutomatically() }
        let first = try #require(await requests.next())
        first.resume(returning: observation)
        await initial.value

        clock.advance(by: .seconds(30))
        let background = Task { await model.refreshHelperAutomatically() }
        let pending = try #require(await requests.next())
        for _ in 0..<3 { await model.refreshAutomatically() }
        #expect(health.state == .checking)
        #expect(statusCalls.withLock { $0 } == 3)
        #expect(sampleCalls.withLock { $0 } == 3)
        #expect(model.statistics == statistics)
        pending.resume(throwing: HelperClientError.timedOut)
        await background.value
        await model.refreshAutomatically()
        #expect(model.statusObservation == .failed)
        #expect(statusCalls.withLock { $0 } == 3)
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
        }, sample: { nil }, record: { _, _, _ in })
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
        let model = ApplicationModel(helper: helper, perform: { _ in try await statuses.value() },
                                     sample: { nil }, record: { _, _, _ in })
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

    @Test(arguments: [false, true], [false, true])
    func failedManualCheckRejectsAnInFlightRefresh(waitingForStatistics: Bool, recoversBeforeReply: Bool) async throws {
        let healthCalls = Mutex(0)
        let recovered = Mutex(false)
        let sampleCalls = Mutex(0)
        let statuses = DeferredReply<TunnelSnapshot>()
        let samples = DeferredReply<TunnelStatistics?>()
        var statusReplies = statuses.requests.makeAsyncIterator()
        var sampleReplies = samples.requests.makeAsyncIterator()
        let health = HelperHealthModel {
            let first = healthCalls.withLock { $0 += 1; return $0 == 1 }
            guard first || recovered.withLock({ $0 }) else { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        let helper = HelperModel(health: health) { _ in
            throw HelperInstallError.authorizationCancelled
        }
        let model = ApplicationModel(helper: helper, perform: { _ in try await statuses.value() }, sample: {
            sampleCalls.withLock { $0 += 1 }
            return waitingForStatistics ? try await samples.value() : nil
        }, record: { _, _, _ in })
        let active = ActiveTunnel(name: try InterfaceName("wg0"), device: "utun7", revision: "revision", startedAt: .now)
        let refresh = Task {
            await model.refreshHelperAutomatically()
            await model.refreshAutomatically()
        }
        let statusReply = try #require(await statusReplies.next())
        if waitingForStatistics {
            statusReply.resume(returning: .init(active: active, state: .active))
            let sampleReply = try #require(await sampleReplies.next())
            await health.recheck()
            if recoversBeforeReply { recovered.withLock { $0 = true }; await health.recheck() }
            sampleReply.resume(returning: nil)
        } else {
            await health.recheck()
            if recoversBeforeReply { recovered.withLock { $0 = true }; await health.recheck() }
            statusReply.resume(returning: .init(active: active, state: .active))
        }
        await refresh.value
        #expect(model.statusObservation == .failed)
        #expect(model.tunnel.state == .unknown)
        #expect(sampleCalls.withLock { $0 } == (waitingForStatistics ? 1 : 0))
    }

    @Test func anUnconfirmedReplyAfterConnectionIsNotTheInitialPlaceholder() async throws {
        let calls = Mutex(0)
        let active = ActiveTunnel(name: try InterfaceName("office"), device: "utun7", revision: "revision", startedAt: .now)
        let model = ApplicationModel(perform: { _ in
            let call = calls.withLock { $0 += 1; return $0 }
            return call == 1 ? .init(active: active, state: .active) : .init(state: .unknown)
        }, sample: { nil })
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
        }, sample: { nil })
        await model.refresh()
        #expect(await model.stopForExit() == false)
        #expect(operations.withLock { $0 } == [.status, .stopForExit])
    }

    @Test func cancellationRecordsTheRequestedAction() async throws {
        let name = try InterfaceName("wg0")
        let operationID = UUID()
        var events: [LogEvent] = []
        let model = ApplicationModel(perform: { operation in
            if operation == .status { return .init(state: .connecting, target: name, operationID: operationID) }
            return .init(state: .inactive)
        }, sample: { nil }, record: { event, _, _ in events.append(event) })
        await model.refresh()
        await model.toggle(name)
        #expect(events == [.cancelling])
    }

    @Test func newerRefreshWinsWhenStatusRepliesArriveOutOfOrder() async throws {
        let statuses = DeferredReply<TunnelSnapshot>()
        var replies = statuses.requests.makeAsyncIterator()
        let model = ApplicationModel(perform: { _ in try await statuses.value() }, sample: { nil })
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

    @Test func oldStatisticsFailureCannotInvalidateNewSample() async throws {
        let samples = DeferredReply<TunnelStatistics?>()
        var replies = samples.requests.makeAsyncIterator()
        let name = try InterfaceName("wg0")
        let active = ActiveTunnel(name: name, device: "utun7", revision: "revision", startedAt: .distantPast)
        let model = ApplicationModel(perform: { _ in .init(active: active, state: .active) }, sample: { try await samples.value() })
        let older = Task { await model.refresh() }
        let first = try #require(await replies.next())
        let newer = Task { await model.refresh() }
        let second = try #require(await replies.next())
        let sample = try TunnelStatistics(name: name, dump: "private\tpublic\t51820\t0\n")
        second.resume(returning: sample)
        await newer.value
        first.resume(throwing: HelperClientError.transportFailure)
        await older.value
        #expect(model.statistics == sample)
        #expect(!model.statisticsUnavailable)
    }
}
