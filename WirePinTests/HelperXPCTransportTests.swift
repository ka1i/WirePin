import Foundation
import Testing
import WirePinCore
@testable import WirePin

@Suite(.timeLimit(.minutes(1)))
struct HelperXPCTransportTests {
    @Test func configuresFixedPrivilegedServiceBeforeOneActivation() throws {
        let channel = ControlledHelperXPCChannel()
        let boundary = HelperXPCBoundarySpy(channel: channel)
        let factory = try HelperXPCTransport.makeFactory(expectedHelper: identity(), makeChannel: boundary.build)
        #expect(boundary.configurations.isEmpty)
        let transport = try factory { _ in }
        #expect(boundary.configurations.count == 1)
        #expect(boundary.configurations.first?.service == "com.ixayda.WirePin.helper")
        #expect(boundary.configurations.first?.options == .privileged)
        #expect(channel.snapshot.operations == ["interface", "requirement", "handlers"])
        #expect(channel.snapshot.interfaceName == "WirePinCore.HelperXPCProtocol")
        #expect(channel.snapshot.requirements == ["identifier \"com.ixayda.WirePin.helper\" and cdhash H\"1111111111111111111111111111111111111111\""])
        try transport.activate()
        try transport.activate()
        #expect(channel.snapshot.operations == ["interface", "requirement", "handlers", "activate"])
        transport.invalidate()
    }

    @Test func rejectsAppIdentityBeforeCreatingChannel() throws {
        let boundary = HelperXPCBoundarySpy(channel: ControlledHelperXPCChannel())
        let app = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin", cdhash: String(repeating: "1", count: 40))
        #expect(throws: HelperHealthClientError.peerRejected) {
            _ = try HelperXPCTransport.makeFactory(expectedHelper: app, makeChannel: boundary.build)
        }
        #expect(boundary.configurations.isEmpty)
        #expect(throws: HelperHealthClientError.peerRejected) { _ = try HelperHealthClient(expectedHelper: app) }
    }

    @Test func clientCreatesAndActivatesChannelOnlyOnFirstRequest() async throws {
        let channel = ControlledHelperXPCChannel()
        let boundary = HelperXPCBoundarySpy(channel: channel)
        let factory = try HelperXPCTransport.makeFactory(expectedHelper: identity(), makeChannel: boundary.build)
        let client = HelperHealthClient(clock: ManualHelperClock(), makeRequestID: { UUID() }, transportFactory: factory)
        #expect(boundary.configurations.isEmpty)
        #expect(channel.snapshot.operations.isEmpty)
        let task = Task { try await client.checkHealth() }
        _ = await channel.requests.next()
        #expect(boundary.configurations.count == 1)
        #expect(channel.snapshot.operations == ["interface", "requirement", "handlers", "activate"])
        #expect(channel.snapshot.sent.count == 1)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(channel.snapshot.invalidations == 1)
        await client.close()
    }

    @Test func refusesSendBeforeActivation() throws {
        let fixture = try Fixture()
        #expect(throws: HelperHealthClientError.transportFailure) {
            try fixture.transport.sendHealth(Data(), requestID: UUID())
        }
        #expect(fixture.channel.snapshot.sent.isEmpty)
    }

    @Test(arguments: [0, 501] as [UInt32])
    func gatesEveryReplyOnActualUIDIncludingFailure(uid: UInt32) async throws {
        let fixture = try Fixture(uid: uid)
        let requestID = UUID()
        try fixture.transport.activate()
        try fixture.transport.sendHealth(Data([7]), requestID: requestID)
        let failure = HealthReply(requestID: requestID, serviceInstanceID: UUID(), sequence: 1,
                                  outcome: .failure(.invalidRequest))
        let bytes = try HealthCodec.encodeReply(failure)
        fixture.channel.deliverReply(bytes)
        let event = await fixture.events.next()
        if uid == 0 {
            guard case .reply(let localID, let data, let evidence) = event else { Issue.record("Expected root reply"); return }
            #expect(localID == requestID)
            #expect(data == bytes)
            #expect(evidence == 0)
        } else { expectFault(event, .peerRejected, requestID: requestID) }
        #expect(fixture.channel.snapshot.uidReads == 1)
        #expect(fixture.channel.snapshot.sent.first == Data([7]))
    }

    @Test(arguments: [1_048_576, 1_048_577])
    func boundsDataBeforeAsyncSink(size: Int) async throws {
        let fixture = try Fixture()
        let requestID = UUID()
        try fixture.transport.activate()
        try fixture.transport.sendHealth(Data(), requestID: requestID)
        fixture.channel.deliverReply(Data(repeating: 42, count: size))
        let event = await fixture.events.next()
        if size == 1_048_576 {
            guard case .reply(let localID, let bytes, let uid) = event else { Issue.record("Expected bounded reply"); return }
            #expect(localID == requestID)
            #expect(bytes.count == size)
            #expect(uid == 0)
        } else { expectFault(event, .oversizedReply, requestID: requestID) }
        #expect(fixture.channel.snapshot.uidReads == 1)
    }

    @Test func nonRootOversizedReplyIsPeerRejection() async throws {
        let fixture = try Fixture(uid: 502)
        let requestID = UUID()
        try fixture.transport.activate()
        try fixture.transport.sendHealth(Data(), requestID: requestID)
        fixture.channel.deliverReply(Data(count: 1_048_577))
        expectFault(await fixture.events.next(), .peerRejected, requestID: requestID)
    }

    @Test func oldConnectionReplyReadsOnlyOriginalUID() async throws {
        let original = try Fixture(uid: 501)
        let replacement = try Fixture(uid: 0)
        let id = UUID()
        try original.transport.activate()
        try original.transport.sendHealth(Data(), requestID: id)
        try replacement.transport.activate()
        original.channel.deliverReply(Data())
        expectFault(await original.events.next(), .peerRejected, requestID: id)
        #expect(original.channel.snapshot.uidReads == 1)
        #expect(replacement.channel.snapshot.uidReads == 0)
    }

    @Test func normalizesProxyNSErrorWithoutLeakingItsDetails() async throws {
        let fixture = try Fixture()
        let id = UUID()
        try fixture.transport.activate()
        try fixture.transport.sendHealth(Data(), requestID: id)
        fixture.channel.deliverError(NSError(domain: "private-peer-details", code: 999,
                                             userInfo: [NSLocalizedDescriptionKey: "must not escape"]))
        expectFault(await fixture.events.next(), .transportFailure, requestID: id)
    }

    @Test func wrongProxyTypeThrowsFixedTransportFailure() throws {
        let fixture = try Fixture(hasHealthProxy: false)
        try fixture.transport.activate()
        #expect(throws: HelperHealthClientError.transportFailure) {
            try fixture.transport.sendHealth(Data(), requestID: UUID())
        }
    }

    @Test func repeatedConnectionCallbacksNeverSendOrReactivate() async throws {
        let fixture = try Fixture()
        try fixture.transport.activate()
        for _ in 0..<2 {
            fixture.channel.interrupt()
            expectFault(await fixture.events.next(), .connectionInterrupted, requestID: nil)
        }
        for _ in 0..<2 {
            fixture.channel.becomeInvalid()
            expectFault(await fixture.events.next(), .connectionInvalidated, requestID: nil)
        }
        #expect(fixture.channel.snapshot.sent.isEmpty)
        #expect(fixture.channel.snapshot.operations.filter { $0 == "activate" }.count == 1)
    }

    @Test func missingServiceErrorAndInvalidationStayFixedTransportClassifications() async throws {
        let fixture = try Fixture()
        let id = UUID()
        try fixture.transport.activate()
        try fixture.transport.sendHealth(Data(), requestID: id)
        fixture.channel.deliverError(NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInvalid))
        expectFault(await fixture.events.next(), .transportFailure, requestID: id)
        fixture.channel.becomeInvalid()
        expectFault(await fixture.events.next(), .connectionInvalidated, requestID: nil)
    }

    @Test func invalidationIsIdempotentAndRevokesLateReply() throws {
        let fixture = try Fixture()
        try fixture.transport.activate()
        try fixture.transport.sendHealth(Data(), requestID: UUID())
        fixture.transport.invalidate()
        fixture.transport.invalidate()
        fixture.channel.deliverReply(Data(count: 1_048_577))
        #expect(fixture.channel.snapshot.invalidations == 1)
        #expect(fixture.channel.snapshot.uidReads == 0)
        #expect(!fixture.channel.snapshot.hasHandlers)
        #expect(throws: HelperHealthClientError.transportFailure) { try fixture.transport.activate() }
    }

    @Test func releaseInvalidatesAndCallbacksDoNotRetainOwner() throws {
        let channel = ControlledHelperXPCChannel()
        let factory = try HelperXPCTransport.makeFactory(expectedHelper: identity(), makeChannel: { _, _ in channel })
        var transport: (any HelperHealthTransport)? = try factory { _ in }
        weak let owner = transport as? HelperXPCTransport
        try transport?.activate()
        try transport?.sendHealth(Data(), requestID: UUID())
        transport = nil
        #expect(owner == nil)
        #expect(channel.snapshot.invalidations == 1)
        #expect(!channel.snapshot.hasHandlers)
        channel.deliverReply(Data())
        channel.deliverError(NSError(domain: "late", code: 1))
        #expect(channel.snapshot.uidReads == 0)
    }

    private func identity() throws -> ExactCodeIdentity { try HelperXPCFixtureIdentity.make() }

    private func expectFault(_ event: HelperTransportEvent, _ expected: HelperTransportFault, requestID: UUID?,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .fault(let actualID, let actual) = event else {
            Issue.record("Expected fixed fault", sourceLocation: sourceLocation); return
        }
        #expect(actualID == requestID, sourceLocation: sourceLocation)
        let matches: Bool = switch (actual, expected) {
        case (.peerRejected, .peerRejected), (.connectionInterrupted, .connectionInterrupted),
             (.connectionInvalidated, .connectionInvalidated), (.transportFailure, .transportFailure),
             (.oversizedReply, .oversizedReply): true
        default: false
        }
        #expect(matches, sourceLocation: sourceLocation)
    }

    private struct Fixture {
        let channel: ControlledHelperXPCChannel
        let events = HelperTestMailbox<HelperTransportEvent>()
        let transport: any HelperHealthTransport
        init(uid: UInt32 = 0, hasHealthProxy: Bool = true) throws {
            let channel = ControlledHelperXPCChannel(uid: uid, hasHealthProxy: hasHealthProxy)
            self.channel = channel
            let events = self.events
            let factory = try HelperXPCTransport.makeFactory(expectedHelper: HelperXPCFixtureIdentity.make(), makeChannel: { _, _ in channel })
            transport = try factory { event in events.send(event) }
        }
    }
}
