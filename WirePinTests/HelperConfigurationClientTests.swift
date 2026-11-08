import Foundation
import Testing
import WirePinCore
@testable import WirePin

@Suite(.timeLimit(.minutes(1)))
struct HelperConfigurationClientTests {
    @Test func authenticatedReplyCompletesOneShotListAndClosesConnection() async throws {
        let channel = ControlledHelperXPCChannel()
        let clock = ManualHelperClock()
        let client = try makeClient(channel, clock)
        let task = Task { try await client.list() }
        let request = try ConfigurationCodec.decodeRequest(await channel.requests.next())
        #expect(request.operation == .list)
        let reply = ConfigurationReply(requestID: request.requestID, serviceInstanceID: UUID(), sequence: 1, outcome: .listed(ConfigurationList(configurations: [])))
        channel.deliverReply(try ConfigurationCodec.encodeReply(reply))
        #expect(try await task.value.configurations.isEmpty)
        #expect(channel.snapshot.invalidations == 1)
    }

    @Test func timeoutNeverResendsMutation() async throws {
        let channel = ControlledHelperXPCChannel()
        let clock = ManualHelperClock()
        let client = try makeClient(channel, clock)
        let source = Data("[Interface]".utf8)
        let task = Task { try await client.importConfiguration(source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("wg0")) }
        _ = await channel.requests.next()
        _ = await clock.sleepStarted.next()
        clock.set(UInt64.max)
        clock.fire()
        await #expect(throws: HelperClientError.timedOut) { try await task.value }
        #expect(channel.snapshot.sent.count == 1)
        #expect(channel.snapshot.invalidations == 1)
    }

    @Test func mismatchedReplyAndNonRootPeerAreRejected() async throws {
        for uid: UInt32 in [0, 501] {
            let channel = ControlledHelperXPCChannel(uid: uid)
            let client = try makeClient(channel, ManualHelperClock())
            let task = Task { try await client.list() }
            _ = await channel.requests.next()
            let reply = ConfigurationReply(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1, outcome: .listed(ConfigurationList(configurations: [])))
            channel.deliverReply(try ConfigurationCodec.encodeReply(reply))
            await #expect(throws: (any Error).self) { try await task.value }
        }
    }

    @Test func cancellationClosesConnectionWithoutRetry() async throws {
        let channel = ControlledHelperXPCChannel()
        let client = try makeClient(channel, ManualHelperClock())
        let task = Task { try await client.list() }
        _ = await channel.requests.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(channel.snapshot.sent.count == 1)
        #expect(channel.snapshot.invalidations == 1)
    }

    private func makeClient(_ channel: ControlledHelperXPCChannel, _ clock: ManualHelperClock) throws -> HelperConfigurationClient {
        let factory = try HelperXPCTransport.makeFactory(expectedHelper: HelperXPCFixtureIdentity.make(), method: .configuration, makeChannel: { _, _ in channel })
        return HelperConfigurationClient(clock: clock, transportFactory: factory)
    }
}
