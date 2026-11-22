import Foundation
import WirePinCore

struct HelperTunnelClient: Sendable {
    private static let sessionID = UUID()
    func perform(_ operation: TunnelOperation) async throws -> TunnelSnapshot {
        switch try await request(operation) {
        case .snapshot(let value): return value
        case .failure(let failure): throw failure
        case .statistics: throw HelperClientError.invalidReply
        }
    }

    func statistics() async throws -> TunnelStatistics? {
        switch try await request(.statistics) {
        case .statistics(let value): return value
        case .failure(let failure): throw failure
        case .snapshot: throw HelperClientError.invalidReply
        }
    }

    private func request(_ operation: TunnelOperation) async throws -> TunnelOutcome {
        let request = try TunnelRequest(deadline: RequestDeadline.after(nanoseconds: HelperProtocolLimits.maximumRequestNanoseconds,
            from: ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(), continuousNanoseconds: SystemContinuousClock.continuousNanoseconds())), operation: operation, clientSessionID: Self.sessionID)
        let client = try HelperRequestClient.live(method: .tunnel)
        let data = try await client.request(TunnelCodec.encode(request), id: request.requestID)
        let reply = try TunnelCodec.decode(TunnelReply.self, from: data)
        guard reply.requestID == request.requestID else { throw HelperClientError.invalidReply }
        return reply.outcome
    }
}
