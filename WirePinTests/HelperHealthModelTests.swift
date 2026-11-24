import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct HelperHealthModelTests {
    @Test func healthyPollingWaitsThirtySecondsAfterCompletion() async {
        let clock = HealthCheckClock()
        let calls = Mutex(0)
        let model = HelperHealthModel(now: { clock.now }) {
            calls.withLock { $0 += 1 }
            return Self.observation()
        }
        await model.refreshAutomatically()
        clock.advance(by: .seconds(29))
        await model.refreshAutomatically()
        #expect(calls.withLock { $0 } == 1)
        clock.advance(by: .seconds(1))
        await model.refreshAutomatically()
        #expect(calls.withLock { $0 } == 2)
        #expect(model.state == .responding)
    }

    @Test func failedPollingWaitsThreeSecondsAndStopsAfterThreeRetries() async {
        let clock = HealthCheckClock()
        let calls = Mutex(0)
        let model = HelperHealthModel(now: { clock.now }) {
            calls.withLock { $0 += 1 }
            throw HelperClientError.timedOut
        }
        await model.refreshAutomatically()
        for expected in 2...4 {
            clock.advance(by: .seconds(2))
            await model.refreshAutomatically()
            #expect(calls.withLock { $0 } == expected - 1)
            clock.advance(by: .seconds(1))
            await model.refreshAutomatically()
            #expect(calls.withLock { $0 } == expected)
        }
        clock.advance(by: .seconds(30))
        await model.refreshAutomatically()
        #expect(calls.withLock { $0 } == 4)
        await model.recheck()
        #expect(calls.withLock { $0 } == 5)
    }

    @Test func manualRecheckAndInvalidationBypassHealthyPollingInterval() async {
        let clock = HealthCheckClock()
        let calls = Mutex(0)
        let model = HelperHealthModel(now: { clock.now }) {
            calls.withLock { $0 += 1 }
            return Self.observation()
        }
        await model.refreshAutomatically()
        await model.recheck()
        #expect(calls.withLock { $0 } == 2)
        model.invalidate()
        await model.refreshAutomatically()
        #expect(calls.withLock { $0 } == 3)
    }

    @Test(arguments: [false, true])
    func backgroundChecksStayQuietAndManualRechecksShareTheirResult(previouslyFailed: Bool) async throws {
        let clock = HealthCheckClock()
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        let calls = Mutex(0)
        let model = HelperHealthModel(now: { clock.now }) {
            calls.withLock { $0 += 1 }
            return try await replies.value()
        }
        let initial = Task { await model.refreshAutomatically() }
        let first = try #require(await requests.next())
        #expect(model.showsCheckProgress)
        if previouslyFailed { first.resume(throwing: HelperClientError.timedOut) }
        else { first.resume(returning: Self.observation()) }
        await initial.value
        let previousState = model.displayState
        clock.advance(by: .seconds(30))
        let automatic = Task { await model.refreshAutomatically() }
        let pending = try #require(await requests.next())
        #expect(!model.showsCheckProgress)
        #expect(model.displayState == previousState)
        let manual = Task { await model.recheck() }
        while !model.showsCheckProgress { await Task.yield() }
        #expect(calls.withLock { $0 } == 2)
        pending.resume(returning: Self.observation())
        await manual.value
        #expect(model.state == .responding)
        #expect(!model.showsCheckProgress)
        await automatic.value
        await model.refreshAutomatically()
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func pollingIntervalStartsWhenTheReplyArrives() async throws {
        let clock = HealthCheckClock()
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        let calls = Mutex(0)
        let model = HelperHealthModel(now: { clock.now }) {
            calls.withLock { $0 += 1 }
            return try await replies.value()
        }
        let initial = Task { await model.refreshAutomatically() }
        let pending = try #require(await requests.next())
        clock.advance(by: .seconds(10))
        pending.resume(returning: Self.observation())
        await initial.value
        clock.advance(by: .seconds(29))
        await model.refreshAutomatically()
        #expect(calls.withLock { $0 } == 1)
    }

    @Test(arguments: [false, true])
    func cancellingASharedCheckPreservesTheLastResult(cancelAutomatic: Bool) async throws {
        let clock = HealthCheckClock()
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        let model = HelperHealthModel(now: { clock.now }) { try await replies.value() }
        let initial = Task { await model.refreshAutomatically() }
        let first = try #require(await requests.next())
        first.resume(returning: Self.observation())
        await initial.value
        clock.advance(by: .seconds(30))
        let automatic = Task { await model.refreshAutomatically() }
        let pending = try #require(await requests.next())
        let manual = Task { await model.recheck() }
        while !model.showsCheckProgress { await Task.yield() }
        if cancelAutomatic { automatic.cancel() } else { manual.cancel() }
        pending.resume(returning: Self.observation())
        await automatic.value
        await manual.value
        #expect(model.state == .responding)
        #expect(!model.showsCheckProgress)
    }

    @Test func invalidatedLateReplyCannotClearANewerChecksProgress() async throws {
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        let model = HelperHealthModel { try await replies.value() }
        let old = Task { await model.refreshAutomatically() }
        let stale = try #require(await requests.next())
        model.invalidate()
        let new = Task { await model.refreshAutomatically() }
        while model.state != .checking { await Task.yield() }
        stale.resume(returning: Self.observation())
        let current = try #require(await requests.next())
        await old.value
        #expect(model.state == .checking)
        #expect(model.lastCompletedState == nil)
        #expect(model.showsCheckProgress)
        current.resume(returning: Self.observation())
        await new.value
        #expect(model.state == .responding)
        #expect(!model.showsCheckProgress)
    }

    nonisolated private static func observation() -> HelperHealthObservation {
        HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
            observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
    }

    @Test func automaticChecksStopAfterTheInitialAttemptAndThreeRetries() async {
        let calls = Mutex(0)
        let model = HelperHealthModel {
            calls.withLock { $0 += 1 }
            throw HelperClientError.transportFailure
        }
        for _ in 0..<8 { await model.refresh() }
        #expect(calls.withLock { $0 } == 4)
        #expect(model.state == .failed(.transportFailure))
    }

    @Test func manualRecheckStartsANewAutomaticRetryBudget() async {
        let calls = Mutex(0)
        let model = HelperHealthModel {
            calls.withLock { $0 += 1 }
            throw HelperClientError.transportFailure
        }
        for _ in 0..<4 { await model.refresh() }
        await model.recheck()
        for _ in 0..<8 { await model.refresh() }
        #expect(calls.withLock { $0 } == 8)
        #expect(model.state == .failed(.transportFailure))
    }

    @Test func successfulCheckRenewsTheAutomaticRetryBudget() async {
        let calls = Mutex(0)
        let model = HelperHealthModel {
            let count = calls.withLock { $0 += 1; return $0 }
            guard count.isMultiple(of: 4) else { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        for _ in 0..<8 { await model.refresh() }
        #expect(calls.withLock { $0 } == 8)
        #expect(model.state == .responding)
    }

    @Test func cancellationDoesNotConsumeAutomaticAttempts() async {
        let calls = Mutex(0)
        let model = HelperHealthModel {
            let count = calls.withLock { $0 += 1; return $0 }
            if count <= 3 { throw CancellationError() }
            throw HelperClientError.transportFailure
        }
        for _ in 0..<8 { await model.refresh() }
        #expect(calls.withLock { $0 } == 7)
        #expect(model.state == .failed(.transportFailure))
    }

    @Test(arguments: [false, true])
    func cancelledProbeIgnoresLateReplies(fails: Bool) async throws {
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        var events: [LogEvent] = []
        let model = HelperHealthModel(record: { event, _ in events.append(event) }) { try await replies.value() }
        let probe = Task { await model.refresh() }
        let pending = try #require(await requests.next())
        probe.cancel()
        if fails { pending.resume(throwing: HelperClientError.transportFailure) }
        else {
            pending.resume(returning: HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1)))
        }
        await probe.value
        #expect(events.isEmpty)
        #expect(model.state == .unchecked)
        #expect(model.lastCompletedState == nil)
    }

    @Test func repeatedProbeFailuresAreLoggedOnceUntilRecovery() async {
        let calls = Mutex(0)
        var events: [LogEvent] = []
        var actions: [LogAction] = []
        let model = HelperHealthModel(record: { event, action in
            events.append(event); actions.append(action)
        }) {
            if calls.withLock({ $0 += 1; return $0 }) != 3 { throw HelperClientError.transportFailure }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        await model.refresh()
        await model.refresh()
        #expect(events == [.operationFailed])
        #expect(actions == [.checkHelper])
        await model.refresh()
        await model.refresh()
        #expect(events == [.operationFailed, .operationFailed])
    }

    @Test func aFailedHealthCheckKeepsItsWarningDuringTheNextPoll() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let calls = Mutex(0)
        let model = HelperHealthModel {
            if calls.withLock({ $0 += 1; return $0 }) == 1 { throw HelperClientError.timedOut }
            for await _ in stream { break }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        await model.refresh()
        let previousDescription = model.description
        let next = Task { await model.refresh() }
        while model.state != .checking { await Task.yield() }
        #expect(model.description == previousDescription)
        #expect(StatusTone.tunnel(for: .unknown, observation: .pending, health: model.displayState) == .warning)
        continuation.yield(()); continuation.finish()
        await next.value
        #expect(StatusTone.tunnel(for: .unknown, observation: .pending, health: model.displayState) == .neutral)
    }

    @Test func pollingPreservesTheLastResultUntilExplicitInvalidation() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let calls = Mutex(0)
        let model = HelperHealthModel {
            let count = calls.withLock { $0 += 1; return $0 }
            if count > 1 {
                for await _ in stream { break }
            }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        await model.refresh()
        let next = Task { await model.refresh() }
        while model.state != .checking { await Task.yield() }
        #expect(model.lastCompletedState == .responding)
        continuation.yield(()); continuation.finish()
        await next.value
        model.invalidate()
        #expect(model.lastCompletedState == nil)
    }

    @Test func acceptedHealthReplyIsRequiredForRespondingState() async {
        let model = HelperHealthModel {
            HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                                    observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        #expect(model.state == .unchecked)
        await model.refresh()
        #expect(model.state == .responding)
    }

    @Test(arguments: [HelperClientError.peerRejected, .invalidReply, .connectionInvalidated, .timedOut])
    func failureNeverClaimsMissingOrAvailableService(_ error: HelperClientError) async {
        let model = HelperHealthModel { throw error }
        await model.refresh()
        #expect(model.state == .failed(error))
        #expect(!model.description.contains("未安装"))
    }

    @Test func cancellationReturnsToUncheckedState() async {
        let model = HelperHealthModel { throw CancellationError() }
        await model.refresh()
        #expect(model.state == .unchecked)
    }

    @Test func invalidationPreventsInFlightHealthReplyFromRestoringOldState() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        var inspections = 0
        let model = HelperHealthModel(inspectInstallation: {
            inspections += 1
            return .present
        }) {
            for await _ in stream { break }
            return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        let task = Task { await model.refresh() }
        while model.state != .checking { await Task.yield() }
        model.invalidate()
        continuation.yield(()); continuation.finish()
        await task.value
        #expect(model.state == .unchecked)
        #expect(model.installationPresence == .unknown)
        #expect(model.serviceStatus == .unchecked)
        #expect(inspections == 0)
    }

    @Test func invalidationCancelsAndFinishesOldCheckBeforeNextCheck() async {
        let probe = HealthCancellationProbe()
        let model = HelperHealthModel { try await probe.check() }
        let first = Task { await model.refresh() }
        while model.state != .checking { await Task.yield() }
        await probe.waitUntilStarted()
        model.invalidate()
        await model.refresh()
        await first.value
        #expect(model.state == .responding)
        #expect(await probe.calls == 2)
    }

    @Test(.enabled(if: Bundle.main.bundleIdentifier?.hasSuffix(".HelperProbe") == true))
    func isolatedUnregisteredServiceReportsConnectionFailure() async {
        let model = HelperHealthModel()
        await model.refresh()
        #expect(model.state == .failed(.connectionInvalidated) || model.state == .failed(.transportFailure))
    }
}

@MainActor
final class HealthCheckClock {
    private(set) var now = ContinuousClock.now

    func advance(by duration: Duration) { now = now.advanced(by: duration) }
}

private actor HealthCancellationProbe {
    var calls = 0
    private var started = false
    private var pending = false
    func waitUntilStarted() async { while !started { await Task.yield() } }
    func check() async throws -> HelperHealthObservation {
        calls += 1
        if calls == 1 {
            started = true
            pending = true
            defer { pending = false }
            try await Task.sleep(for: .seconds(2))
        }
        if pending { throw HelperClientError.busy }
        return HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
            observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
    }
}
