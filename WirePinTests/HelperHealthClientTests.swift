import Foundation
import Testing
import Synchronization
import WirePinCore
@testable import WirePin

@Suite(.timeLimit(.minutes(1)))
struct HelperHealthClientTests {
    @Test func immediateHealthyReplyUsesThirtySecondRequestAndFiveSecondAllowance() async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        let request = try HealthCodec.decodeRequest(sent.data)
        #expect(request.requestID == sent.requestID)
        #expect(request.deadline.continuousNanoseconds == 30_000_000_100)
        let timer = await fixture.clock.sleepStarted.next()
        #expect(timer.continuousNanoseconds == 35_000_000_100)
        #expect(connection.snapshot.active)
        try await connection.reply(sent.requestID)
        let result = try await task.value
        #expect(result.requestID == sent.requestID)
        #expect(result.serviceInstanceID == HelperClientFixture.instance)
        #expect(result.sequence == 1)
        #expect(result.observedAt.continuousNanoseconds == 100)
        await fixture.clock.sleepCancelled.next()
        #expect(fixture.clock.activeSleeps == 0)
        await fixture.client.close()
    }

    @Test func busyDoesNotSendOrReplaceThePendingRequest() async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        await #expect(throws: HelperHealthClientError.busy) { try await fixture.client.checkHealth() }
        #expect(connection.snapshot.sendCount == 1)
        try await connection.reply(sent.requestID)
        _ = try await task.value
        await fixture.client.close()
    }

    @Test func closeFinishesPendingAndRejectsAllFurtherWork() async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        await fixture.client.close()
        await fixture.client.close()
        await #expect(throws: HelperHealthClientError.closed) { try await task.value }
        await #expect(throws: HelperHealthClientError.closed) { try await fixture.client.checkHealth() }
        await fixture.clock.sleepCancelled.next()
        #expect(connection.snapshot.invalidated)
        #expect(fixture.clock.activeSleeps == 0)
        try await connection.reply(sent.requestID)
        await connection.emit(.fault(requestID: nil, .connectionInvalidated))
        #expect(connection.snapshot.sendCount == 1)
    }

    @Test(arguments: HealthFailureCode.allCases)
    func matchingRemoteFailurePreservesFixedCode(code: HealthFailureCode) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        try await connection.reply(sent.requestID, outcome: .failure(code))
        await #expect(throws: HelperHealthClientError.remoteFailure(code)) { try await task.value }
        await fixture.client.close()
    }

    @Test(arguments: ["wrong-id", "nil-id", "nil-success", "oversized", "version", "malformed", "zero-sequence", "zero-failure", "reported-uid"])
    func invalidRepliesRetireConnection(kind: String) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        var data = try HealthCodec.encodeReply(HealthReply(requestID: sent.requestID, serviceInstanceID: HelperClientFixture.instance,
            sequence: ["zero-sequence", "zero-failure"].contains(kind) ? 0 : 1,
            outcome: kind == "zero-failure" ? .failure(.capacityExceeded) : .success(HealthSuccess(helperEffectiveUID: kind == "reported-uid" ? 501 : 0))))
        switch kind {
        case "wrong-id": data = try HealthCodec.encodeReply(HealthReply(requestID: UUID(), serviceInstanceID: HelperClientFixture.instance, sequence: 1, outcome: .success(HealthSuccess(helperEffectiveUID: 0))))
        case "nil-id": data = try HealthCodec.encodeReply(.parsingFailure(requestID: nil, serviceInstanceID: HelperClientFixture.instance, sequence: 1, code: .invalidRequest))
        case "nil-success":
            var fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            fields.removeValue(forKey: "requestID")
            data = try JSONSerialization.data(withJSONObject: fields)
        case "oversized": data = Data(repeating: 32, count: 1_048_577)
        case "version": data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"major\":1", with: "\"major\":2").utf8)
        case "malformed": data = Data("{\"outcome\":{\"kind\":\"unexpected\"}}".utf8)
        default: break
        }
        await connection.emit(.reply(requestID: sent.requestID, data: data, effectiveUID: 0))
        await #expect(throws: HelperHealthClientError.invalidReply) { try await task.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test(arguments: [false, true])
    func actualPeerUIDIsCheckedBeforeDecoding(success: Bool) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        if success { try await connection.reply(sent.requestID, uid: 501) }
        else { await connection.emit(.reply(requestID: sent.requestID, data: Data("garbage".utf8), effectiveUID: 501)) }
        await #expect(throws: HelperHealthClientError.peerRejected) { try await task.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test(arguments: [HelperTransportFault.peerRejected, .connectionInterrupted, .connectionInvalidated, .transportFailure, .oversizedReply])
    func transportFaultHasFixedClassification(fault: HelperTransportFault) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        await connection.emit(.fault(requestID: sent.requestID, fault))
        let expected: HelperHealthClientError = switch fault {
        case .peerRejected: .peerRejected
        case .connectionInterrupted: .connectionInterrupted
        case .connectionInvalidated: .connectionInvalidated
        case .transportFailure: .transportFailure
        case .oversizedReply: .invalidReply
        }
        await #expect(throws: expected) { try await task.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test(arguments: [34_999_999_999 as UInt64, 35_000_000_000, 40_000_000_000])
    func replyChecksAbsoluteDeadlineEvenWhenTimerHasNotFired(elapsed: UInt64) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        fixture.clock.set(100 + elapsed)
        try await connection.reply(sent.requestID)
        if elapsed < 35_000_000_000 { _ = try await task.value }
        else { await #expect(throws: HelperHealthClientError.timedOut) { try await task.value } }
        await fixture.client.close()
    }

    @Test func timerTerminatesRequestAfterSleepAcrossDeadline() async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        fixture.clock.set(60_000_000_100)
        fixture.clock.fire()
        await #expect(throws: HelperHealthClientError.timedOut) { try await task.value }
        #expect(connection.snapshot.invalidated)
        try await connection.reply(sent.requestID)
        await fixture.client.close()
    }

    @Test(arguments: [false, true])
    func clockOrBootFailureRejectsReply(changedBoot: Bool) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        if changedBoot { fixture.clock.set(101, boot: UUID()) } else { fixture.clock.fail() }
        try await connection.reply(sent.requestID)
        await #expect(throws: HelperHealthClientError.clockFailure) { try await task.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test(arguments: [UInt64.max, UInt64.max - 32_000_000_000])
    func deadlineOverflowFailsBeforeCreatingConnection(now: UInt64) async throws {
        let fixture = HelperClientFixture()
        fixture.clock.set(now)
        await #expect(throws: HelperHealthClientError.clockFailure) { try await fixture.client.checkHealth() }
        #expect(fixture.clock.activeSleeps == 0)
        #expect(fixture.createdCount == 0)
        await fixture.client.close()
    }

    @Test func preCancelledCallDoesNotSend() async throws {
        let fixture = HelperClientFixture()
        let start = HelperTestMailbox<Void>()
        let task = Task {
            await start.next()
            return try await fixture.client.checkHealth()
        }
        task.cancel()
        start.send(())
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.createdCount == 0)
        await fixture.client.close()
    }

    @Test func cancellationRetiresOldGenerationAndNeverReplaysRequest() async throws {
        let fixture = HelperClientFixture()
        let (oldTask, old, oldSent) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        oldTask.cancel()
        await #expect(throws: CancellationError.self) { try await oldTask.value }
        await fixture.clock.sleepCancelled.next()
        #expect(old.snapshot.invalidated)
        let (newTask, new, newSent) = await fixture.begin()
        #expect(new !== old)
        #expect(newSent.requestID != oldSent.requestID)
        _ = await fixture.clock.sleepStarted.next()
        try await old.reply(oldSent.requestID, sequence: 900)
        await old.emit(.fault(requestID: nil, .connectionInvalidated))
        await old.emit(.fault(requestID: oldSent.requestID, .transportFailure))
        #expect(!new.snapshot.invalidated)
        #expect(new.snapshot.sendCount == 1)
        try await new.reply(newSent.requestID, instance: UUID())
        _ = try await newTask.value
        await fixture.client.close()
    }

    @Test func duplicateReplyAndStaleRequestFaultCannotCompleteNextRequest() async throws {
        let fixture = HelperClientFixture()
        let (firstTask, connection, first) = await fixture.begin()
        try await connection.reply(first.requestID)
        _ = try await firstTask.value
        let nextTask = Task { try await fixture.client.checkHealth() }
        let next = await connection.sent.next()
        try await connection.reply(first.requestID)
        await connection.emit(.fault(requestID: first.requestID, .transportFailure))
        #expect(!connection.snapshot.invalidated)
        try await connection.reply(next.requestID, sequence: 3)
        #expect(try await nextTask.value.sequence == 3)
        #expect(connection.snapshot.activationCount == 1)
        await fixture.client.close()
    }

    @Test(arguments: ["regression", "equal", "instance"])
    func sameConnectionEnforcesInstanceAndIncreasingSequence(kind: String) async throws {
        let fixture = HelperClientFixture()
        let (firstTask, connection, first) = await fixture.begin()
        try await connection.reply(first.requestID, sequence: 4)
        _ = try await firstTask.value
        let nextTask = Task { try await fixture.client.checkHealth() }
        let next = await connection.sent.next()
        try await connection.reply(next.requestID, sequence: kind == "regression" ? 3 : 4,
                                   instance: kind == "instance" ? UUID() : HelperClientFixture.instance)
        await #expect(throws: HelperHealthClientError.invalidReply) { try await nextTask.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test(arguments: ["forward", "regression", "instance"])
    func failureAdvancesEnvelopeBaselineWithoutProducingObservation(kind: String) async throws {
        let fixture = HelperClientFixture()
        let (firstTask, connection, first) = await fixture.begin()
        try await connection.reply(first.requestID, sequence: 10, outcome: .failure(.capacityExceeded))
        await #expect(throws: HelperHealthClientError.remoteFailure(.capacityExceeded)) { try await firstTask.value }
        let nextTask = Task { try await fixture.client.checkHealth() }
        let next = await connection.sent.next()
        try await connection.reply(next.requestID, sequence: kind == "regression" ? 9 : 11,
                                   instance: kind == "instance" ? UUID() : HelperClientFixture.instance)
        if kind == "forward" { #expect(try await nextTask.value.sequence == 11) }
        else { await #expect(throws: HelperHealthClientError.invalidReply) { try await nextTask.value } }
        await fixture.client.close()
    }

    @Test(arguments: [false, true])
    func remoteFailureCannotBypassEstablishedEnvelopeBaseline(changedInstance: Bool) async throws {
        let fixture = HelperClientFixture()
        let (firstTask, connection, first) = await fixture.begin()
        try await connection.reply(first.requestID, sequence: 10)
        _ = try await firstTask.value
        let nextTask = Task { try await fixture.client.checkHealth() }
        let next = await connection.sent.next()
        try await connection.reply(next.requestID, sequence: changedInstance ? 1 : 9,
                                   instance: changedInstance ? UUID() : HelperClientFixture.instance,
                                   outcome: .failure(.capacityExceeded))
        await #expect(throws: HelperHealthClientError.invalidReply) { try await nextTask.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test(arguments: ["factory", "activate", "send"])
    func synchronousTransportFailuresCompleteAndCleanUp(stage: String) async throws {
        let fixture = HelperClientFixture(factoryError: stage == "factory" ? .transportFailure : nil,
            activationError: stage == "activate" ? .peerRejected : nil,
            sendError: stage == "send" ? .transportFailure : nil)
        let task = Task { try await fixture.client.checkHealth() }
        let expected: HelperHealthClientError = stage == "activate" ? .peerRejected : .transportFailure
        await #expect(throws: expected) { try await task.value }
        if stage != "factory" {
            let connection = await fixture.connections.next()
            #expect(connection.snapshot.invalidated)
            await fixture.clock.sleepCancelled.next()
        }
        #expect(fixture.clock.activeSleeps == 0)
        await fixture.client.close()
    }

    @Test func cancellationDuringSynchronousRegistrationCannotBeLost() async throws {
        let handle = Mutex<Task<HelperHealthObservation, any Error>?>(nil)
        let fixture = HelperClientFixture(makeRequestID: {
            handle.withLock { $0?.cancel() }
            return UUID()
        })
        let start = HelperTestMailbox<Void>()
        let task = Task {
            await start.next()
            return try await fixture.client.checkHealth()
        }
        handle.withLock { $0 = task }
        start.send(())
        await #expect(throws: CancellationError.self) { try await task.value }
        let connection = await fixture.connections.next()
        #expect(connection.snapshot.invalidated)
        await fixture.clock.sleepCancelled.next()
        #expect(fixture.clock.activeSleeps == 0)
        await fixture.client.close()
    }

    @Test(arguments: ["reply", "fault", "cancel", "timeout"])
    func firstTerminalEventWinsAndAllFollowingEventsAreHarmless(first: String) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, sent) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        switch first {
        case "reply":
            try await connection.reply(sent.requestID)
            _ = try await task.value
        case "fault":
            await connection.emit(.fault(requestID: sent.requestID, .transportFailure))
            await #expect(throws: HelperHealthClientError.transportFailure) { try await task.value }
        case "cancel":
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        default:
            fixture.clock.set(35_000_000_100)
            fixture.clock.fire()
            await #expect(throws: HelperHealthClientError.timedOut) { try await task.value }
        }
        task.cancel()
        try await connection.reply(sent.requestID)
        await connection.emit(.fault(requestID: sent.requestID, .transportFailure))
        fixture.clock.fire()
        await fixture.client.close()
        #expect(fixture.clock.activeSleeps == 0)
        #expect(connection.snapshot.sendCount == 1)
    }

    @Test(arguments: [false, true])
    func timerChecksClockFailureAndBootChange(changedBoot: Bool) async throws {
        let fixture = HelperClientFixture()
        let (task, connection, _) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        if changedBoot { fixture.clock.set(35_000_000_100, boot: UUID()) }
        else { fixture.clock.fail() }
        fixture.clock.fire()
        await #expect(throws: HelperHealthClientError.clockFailure) { try await task.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test func failedInitialClockDoesNotCreateTransport() async throws {
        let fixture = HelperClientFixture()
        fixture.clock.fail()
        await #expect(throws: HelperHealthClientError.clockFailure) { try await fixture.client.checkHealth() }
        #expect(fixture.createdCount == 0)
        await fixture.client.close()
    }

    @Test func idleConnectionInvalidationForcesFreshConnectionWithFreshSequenceTrust() async throws {
        let fixture = HelperClientFixture()
        let (firstTask, firstConnection, first) = await fixture.begin()
        try await firstConnection.reply(first.requestID, sequence: 100)
        _ = try await firstTask.value
        await firstConnection.emit(.fault(requestID: nil, .connectionInterrupted))
        let (nextTask, nextConnection, next) = await fixture.begin()
        #expect(firstConnection !== nextConnection)
        try await nextConnection.reply(next.requestID, sequence: 1)
        _ = try await nextTask.value
        await fixture.client.close()
    }

    @Test func clockSleepFailureRetiresPendingConnection() async throws {
        let fixture = HelperClientFixture()
        let (task, connection, _) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        fixture.clock.failSleep()
        await #expect(throws: HelperHealthClientError.clockFailure) { try await task.value }
        #expect(connection.snapshot.invalidated)
        #expect(fixture.clock.activeSleeps == 0)
        await fixture.client.close()
    }

    @Test func earlyClockWakeIsClockFailureRatherThanSuccessfulHealth() async throws {
        let fixture = HelperClientFixture()
        let (task, connection, _) = await fixture.begin()
        _ = await fixture.clock.sleepStarted.next()
        fixture.clock.fire()
        await #expect(throws: HelperHealthClientError.clockFailure) { try await task.value }
        #expect(connection.snapshot.invalidated)
        await fixture.client.close()
    }

    @Test func connectionGenerationDoesNotUseInjectedRequestIDGenerator() async throws {
        let fixedID = UUID()
        let fixture = HelperClientFixture(makeRequestID: { fixedID })
        let (firstTask, firstConnection, first) = await fixture.begin()
        firstTask.cancel()
        await #expect(throws: CancellationError.self) { try await firstTask.value }
        let (nextTask, nextConnection, next) = await fixture.begin()
        #expect(first.requestID == fixedID)
        #expect(next.requestID == fixedID)
        #expect(firstConnection !== nextConnection)
        try await firstConnection.reply(first.requestID)
        try await nextConnection.reply(next.requestID)
        _ = try await nextTask.value
        await fixture.client.close()
    }

    @Test func liveClockHasStableBootContinuousSamplesAndCancellableResponseWait() async throws {
        let clock = SystemHelperClientClock()
        let first = try clock.now()
        let second = try clock.now()
        #expect(first.bootSessionID == second.bootSessionID)
        #expect(second.continuousNanoseconds >= first.continuousNanoseconds)
        let response = try RequestDeadline.after(nanoseconds: 30_000_000_000, from: second).responseDeadline()
        let wait = Task { try await clock.sleep(until: response) }
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
        let shortDeadline = try RequestDeadline.after(nanoseconds: 1_000_000, from: clock.now())
        try await clock.sleep(until: shortDeadline)
        #expect(try clock.now().continuousNanoseconds >= shortDeadline.continuousNanoseconds)
        let expired = RequestDeadline(bootSessionID: first.bootSessionID, continuousNanoseconds: 0)
        try await clock.sleep(until: expired)
        await #expect(throws: HelperHealthClientError.clockFailure) {
            try await clock.sleep(until: RequestDeadline(bootSessionID: UUID(), continuousNanoseconds: 0))
        }
    }
}
