import Foundation
import Testing
import WirePinCore
@testable import WirePin

struct HelperRequestClientTests {
    @Test func cancellationFinishesRequestAndInvalidatesConnection() async throws {
        let channel = ControlledHelperXPCChannel()
        let client = try HelperRequestClient(factory: HelperXPCTransport.makeFactory(expectedHelper: HelperXPCFixtureIdentity.make(), method: .tunnel, makeChannel: { _, _ in channel }))
        let task = Task { try await client.request(Data([1]), id: UUID()) }
        _ = await channel.requests.next()
        task.cancel()
        do { _ = try await task.value; Issue.record("Cancellation must not return a reply") }
        catch { #expect(error is CancellationError) }
        #expect(channel.snapshot.invalidations == 1)
    }

    @Test func nonRootReplyIsRejected() async throws {
        let channel = ControlledHelperXPCChannel(uid: 501)
        let client = try HelperRequestClient(factory: HelperXPCTransport.makeFactory(expectedHelper: HelperXPCFixtureIdentity.make(), method: .tunnel, makeChannel: { _, _ in channel }))
        let task = Task { try await client.request(Data([1]), id: UUID()) }
        _ = await channel.requests.next()
        channel.deliverReply(Data([2]))
        do { _ = try await task.value; Issue.record("Non-root reply must fail") }
        catch { #expect(error as? HelperClientError == .peerRejected) }
    }
}
