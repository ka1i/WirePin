import Foundation
import WirePinCore

enum HelperClientError: Error, Equatable, Sendable {
    case busy, closed, peerRejected, invalidReply, timedOut
    case connectionInterrupted, connectionInvalidated, transportFailure, clockFailure
    case remoteFailure(HealthFailureCode)
}

enum HelperTransportFault: Sendable {
    case peerRejected, connectionInterrupted, connectionInvalidated, transportFailure, oversizedReply
}

enum HelperTransportEvent: Sendable {
    /// The local ID associates the proxy callback; the decoded envelope must match it too.
    case reply(requestID: UUID, data: Data, effectiveUID: UInt32)
    /// A nil ID denotes a connection-wide event, rather than a request proxy error.
    case fault(requestID: UUID?, HelperTransportFault)
}

/// Factories return an inactive connection. Methods must return promptly and never await the sink.
/// Only bounded data, system peer evidence and fixed faults may cross the async sink boundary.
protocol HelperTransport: Sendable {
    func activate() throws
    func send(_ data: Data, requestID: UUID) throws
    func invalidate()
}

typealias HelperTransportFactory = @Sendable (
    _ sink: @escaping @Sendable (HelperTransportEvent) async -> Void
) throws -> any HelperTransport
