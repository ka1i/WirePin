import Foundation

public enum TunnelState: String, Codable, Sendable {
    case inactive, connecting, active, disconnecting, switching, failed, unknown
    public var title: String {
        switch self {
        case .inactive: "未连接"
        case .connecting: "连接中"
        case .active: "已连接"
        case .disconnecting: "断开中"
        case .switching: "切换中"
        case .failed: "操作失败"
        case .unknown: "状态未确认"
        }
    }
}

public struct ActiveTunnel: Codable, Equatable, Sendable {
    public let name: InterfaceName
    public let device: String
    public let revision: String
    public let startedAt: Date
    public let executionRevision: String?
    public let lastObservedAt: Date?
    public init(name: InterfaceName, device: String, revision: String, startedAt: Date, executionRevision: String? = nil, lastObservedAt: Date? = nil) {
        self.name = name; self.device = device; self.revision = revision; self.startedAt = startedAt
        self.executionRevision = executionRevision; self.lastObservedAt = lastObservedAt
    }
    public func observed(at date: Date) -> Self {
        Self(name: name, device: device, revision: revision, startedAt: startedAt, executionRevision: executionRevision, lastObservedAt: date)
    }
}

public struct TunnelSnapshot: Codable, Equatable, Sendable {
    public var active: ActiveTunnel?
    public var state: TunnelState
    public var target: InterfaceName?
    public var operationID: UUID?
    public var failure: String?
    public var accumulatedSeconds: [String: TimeInterval]
    public init(active: ActiveTunnel? = nil, state: TunnelState = .inactive, target: InterfaceName? = nil,
                operationID: UUID? = nil, failure: String? = nil, accumulatedSeconds: [String: TimeInterval] = [:]) {
        self.active = active; self.state = state; self.target = target; self.operationID = operationID
        self.failure = failure; self.accumulatedSeconds = accumulatedSeconds
    }
}

public enum TunnelOperation: Codable, Equatable, Sendable {
    case status, statistics, connect(InterfaceName), disconnect(InterfaceName), cancel(UUID), stopForExit
}
public struct TunnelRequest: Codable, Sendable {
    public let version: ProtocolVersion
    public let requestID: UUID
    public let deadline: RequestDeadline
    public let operation: TunnelOperation
    public let clientSessionID: UUID
    public init(requestID: UUID = UUID(), deadline: RequestDeadline, operation: TunnelOperation, clientSessionID: UUID = UUID()) {
        version = .current; self.requestID = requestID; self.deadline = deadline; self.operation = operation; self.clientSessionID = clientSessionID
    }
}
public enum TunnelFailure: String, Codable, Error, Sendable { case invalidRequest, busy, unavailable, unconfirmed, unauthorized }
public enum TunnelOutcome: Codable, Sendable { case snapshot(TunnelSnapshot), statistics(TunnelStatistics?), failure(TunnelFailure) }
public struct TunnelReply: Codable, Sendable {
    public let requestID: UUID
    public let outcome: TunnelOutcome
    public init(requestID: UUID, outcome: TunnelOutcome) { self.requestID = requestID; self.outcome = outcome }
}
public enum TunnelCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data { try HelperMessageCodec.encodeMessage(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try HelperMessageCodec.decodeMessage(data) }
}
