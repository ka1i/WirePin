import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePinHelper

struct HealthServiceTests {
    private let boot = UUID()
    private let now: UInt64 = 1_000_000_000

    @Test func healthCorrelatesRequestAndReportsInjectedProcessUID() throws {
        let service = makeService()
        let request = request()
        let reply = try decode(service.handle(HealthCodec.encodeRequest(request)))
        #expect(reply.requestID == request.requestID)
        #expect(reply.outcome == .success(HealthSuccess(helperEffectiveUID: 501)))
        #expect(reply.sequence == 1)
    }

    @Test func newRepliesIncreaseSequenceWithinOneServiceInstance() throws {
        let service = makeService()
        let first = try decode(service.handle(HealthCodec.encodeRequest(request())))
        let second = try decode(service.handle(HealthCodec.encodeRequest(request())))
        #expect(first.serviceInstanceID == second.serviceInstanceID)
        #expect(second.sequence == first.sequence + 1)
        let restarted = try decode(makeService().handle(HealthCodec.encodeRequest(request())))
        #expect(restarted.serviceInstanceID != first.serviceInstanceID)
    }

    @Test func repeatedSemanticRequestReturnsOriginalReplyWithoutAdvancingSequence() throws {
        let service = makeService()
        let data = try HealthCodec.encodeRequest(request())
        let first = try service.handle(data)
        let reordered = try JSONSerialization.data(
            withJSONObject: JSONSerialization.jsonObject(with: data), options: [.prettyPrinted, .sortedKeys]
        )
        #expect(try service.handle(reordered) == first)
        let next = try decode(service.handle(HealthCodec.encodeRequest(request())))
        #expect(next.sequence == 2)
    }

    @Test func requestIDCannotBeReusedForDifferentSemanticContent() throws {
        let service = makeService()
        let first = request()
        _ = try service.handle(HealthCodec.encodeRequest(first))
        let changed = HealthRequest(
            requestID: first.requestID,
            deadline: RequestDeadline(bootSessionID: boot, continuousNanoseconds: now + 2_000_000_000)
        )
        #expect(try decode(service.handle(HealthCodec.encodeRequest(changed))).outcome == .failure(.requestIDConflict))
        #expect(try decode(service.handle(HealthCodec.encodeRequest(first))).outcome == .success(HealthSuccess(helperEffectiveUID: 501)))
    }

    @Test func expiredRequestCannotReplayPreviousSuccess() throws {
        let clock = Mutex<UInt64>(now)
        let service = HealthService(bootSessionID: boot, helperEffectiveUID: 501, now: { clock.withLock { $0 } })
        let value = request()
        let data = try HealthCodec.encodeRequest(value)
        _ = try service.handle(data)
        clock.withLock { $0 = value.deadline.continuousNanoseconds }
        #expect(try decode(service.handle(data)).outcome == .failure(.deadlineExpired))
    }

    @Test func oldestTerminalRecordIsEvictedAtTheDocumentedCapacity() throws {
        let service = makeService()
        let first = try HealthCodec.encodeRequest(request())
        let second = try HealthCodec.encodeRequest(request())
        let originalFirst = try service.handle(first)
        let originalSecond = try service.handle(second)
        for _ in 2..<128 { _ = try service.handle(HealthCodec.encodeRequest(request())) }
        #expect(try service.handle(first) == originalFirst)
        _ = try service.handle(HealthCodec.encodeRequest(request()))
        #expect(try service.handle(second) == originalSecond)
        let retried = try decode(service.handle(first))
        #expect(retried.sequence == 130)
    }

    @Test func parseFailurePreservesSafelyRecoverableRequestID() throws {
        let service = makeService()
        let id = UUID()
        let value: [String: Any] = ["requestID": id.uuidString, "version": ["major": 999], "action": "health"]
        let data = try JSONSerialization.data(withJSONObject: value)
        let reply = try decode(service.handle(data))
        #expect(reply.requestID == id)
        #expect(reply.outcome == .failure(.unsupportedVersion))
    }

    @Test func invalidInputDoesNotEchoArbitraryText() throws {
        let service = makeService()
        let secret = "arbitrary-private-input-never-return"
        let replyData = try service.handle(Data(secret.utf8))
        #expect(!String(decoding: replyData, as: UTF8.self).contains(secret))
        let reply = try decode(replyData)
        #expect(reply.requestID == nil)
        #expect(reply.outcome == .failure(.invalidRequest))
        #expect(replyData.count <= HelperProtocolLimits.maximumMessageBytes)
    }

    @Test func oversizedMessageIsRejectedBeforeParsingOrRecoveringItsID() throws {
        let reply = try decode(makeService().handle(Data(repeating: 0x20, count: 1_048_577)))
        #expect(reply.requestID == nil)
        #expect(reply.outcome == .failure(.messageTooLarge))
    }

    @Test func wrongBootAndExcessiveBudgetAreRejected() throws {
        let service = makeService()
        let wrongBoot = HealthRequest(requestID: UUID(), deadline: RequestDeadline(bootSessionID: UUID(), continuousNanoseconds: now + 1))
        #expect(try decode(service.handle(HealthCodec.encodeRequest(wrongBoot))).outcome == .failure(.bootSessionMismatch))
        let tooFar = HealthRequest(requestID: UUID(), deadline: RequestDeadline(bootSessionID: boot, continuousNanoseconds: now + 30_000_000_001))
        #expect(try decode(service.handle(HealthCodec.encodeRequest(tooFar))).outcome == .failure(.deadlineOutOfRange))
    }

    @Test func concurrentRequestsReceiveUniqueSequences() async throws {
        let service = makeService()
        let messages = try (0..<32).map { _ in try HealthCodec.encodeRequest(request()) }
        let replies = try await withThrowingTaskGroup(of: HealthReply.self) { group in
            for message in messages { group.addTask { try HealthCodec.decodeReply(service.handle(message)) } }
            var replies: [HealthReply] = []
            for try await reply in group { replies.append(reply) }
            return replies
        }
        #expect(Set(replies.map(\.sequence)) == Set(UInt64(1)...UInt64(32)))
        #expect(Set(replies.map(\.serviceInstanceID)).count == 1)
    }

    @Test func concurrentIdenticalRequestsShareOneTerminalReply() async throws {
        let service = makeService()
        let message = try HealthCodec.encodeRequest(request())
        let replies = try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<32 { group.addTask { try service.handle(message) } }
            var replies: [Data] = []
            for try await reply in group { replies.append(reply) }
            return replies
        }
        #expect(Set(replies).count == 1)
        #expect(try decode(replies[0]).sequence == 1)
        #expect(try decode(service.handle(HealthCodec.encodeRequest(request()))).sequence == 2)
    }

    private func makeService() -> HealthService {
        let now = now
        return HealthService(bootSessionID: boot, helperEffectiveUID: 501, now: { now })
    }

    private func request() -> HealthRequest {
        HealthRequest(requestID: UUID(), deadline: RequestDeadline(bootSessionID: boot, continuousNanoseconds: now + 1_000_000_000))
    }

    private func decode(_ data: Data) throws -> HealthReply { try HealthCodec.decodeReply(data) }
}
