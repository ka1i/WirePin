import Foundation

public enum HealthFailureCode: String, Codable, CaseIterable, Sendable, Error {
    case invalidRequest, unsupportedVersion, unsupportedAction, messageTooLarge
    case deadlineExpired, deadlineOutOfRange, bootSessionMismatch
    case requestIDConflict, capacityExceeded

    fileprivate var permitsUnidentifiedRequest: Bool {
        switch self {
        case .invalidRequest, .unsupportedVersion, .unsupportedAction, .messageTooLarge: true
        default: false
        }
    }
}

extension HelperProtocolError {
    public var failureCode: HealthFailureCode {
        switch self {
        case .invalidRequest: .invalidRequest
        case .unsupportedVersion: .unsupportedVersion
        case .unsupportedAction: .unsupportedAction
        case .messageTooLarge: .messageTooLarge
        case .deadlineExpired: .deadlineExpired
        case .deadlineOutOfRange: .deadlineOutOfRange
        case .bootSessionMismatch: .bootSessionMismatch
        }
    }
}

public enum HealthAction: String, Codable, Equatable, Sendable {
    case health
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let action = try container.decode(String.self)
        guard action == Self.health.rawValue else { throw HelperProtocolError.unsupportedAction }
        self = .health
    }
}

public struct HealthRequest: Codable, Equatable, Sendable {
    public let version: ProtocolVersion
    public let requestID: UUID
    public let action: HealthAction
    public let deadline: RequestDeadline

    public init(version: ProtocolVersion = .current, requestID: UUID, deadline: RequestDeadline) {
        self.version = version
        self.requestID = requestID
        action = .health
        self.deadline = deadline
    }
}

public struct HealthSuccess: Codable, Equatable, Sendable {
    /// Reported by the helper; this value is not proof of the peer's code identity.
    public let helperEffectiveUID: UInt32
    public let runtimeVersions: WireGuardRuntimeVersions?
    public init(helperEffectiveUID: UInt32, runtimeVersions: WireGuardRuntimeVersions? = nil) {
        self.helperEffectiveUID = helperEffectiveUID; self.runtimeVersions = runtimeVersions
    }
}

public enum HealthOutcome: Codable, Equatable, Sendable {
    case success(HealthSuccess)
    case failure(HealthFailureCode)

    private enum CodingKeys: String, CodingKey { case kind, success, failure }
    private enum Kind: String, Codable { case success, failure }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .success:
            guard container.contains(.success), !container.contains(.failure) else {
                throw HelperProtocolError.invalidRequest
            }
            self = .success(try container.decode(HealthSuccess.self, forKey: .success))
        case .failure:
            guard container.contains(.failure), !container.contains(.success) else {
                throw HelperProtocolError.invalidRequest
            }
            self = .failure(try container.decode(HealthFailureCode.self, forKey: .failure))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .success(let value):
            try container.encode(Kind.success, forKey: .kind)
            try container.encode(value, forKey: .success)
        case .failure(let code):
            try container.encode(Kind.failure, forKey: .kind)
            try container.encode(code, forKey: .failure)
        }
    }
}

public struct HealthReply: Codable, Equatable, Sendable {
    public let version: ProtocolVersion
    public let requestID: UUID?
    public let serviceInstanceID: UUID
    /// Generation order within this service instance, not cross-connection arrival order.
    public let sequence: UInt64
    public let outcome: HealthOutcome

    public init(version: ProtocolVersion = .current, requestID: UUID, serviceInstanceID: UUID,
                sequence: UInt64, outcome: HealthOutcome) {
        self.version = version
        self.requestID = requestID
        self.serviceInstanceID = serviceInstanceID
        self.sequence = sequence
        self.outcome = outcome
    }

    /// A nil ID is reserved for parsing failures where the caller could not safely identify it.
    /// A recoverable ID must be preserved even when version or action is unsupported.
    public static func parsingFailure(version: ProtocolVersion = .current, requestID: UUID?,
                                      serviceInstanceID: UUID, sequence: UInt64,
                                      code: HealthFailureCode) throws -> HealthReply {
        guard requestID != nil || code.permitsUnidentifiedRequest else {
            throw HelperProtocolError.invalidRequest
        }
        return HealthReply(version: version, optionalRequestID: requestID,
                           serviceInstanceID: serviceInstanceID, sequence: sequence, outcome: .failure(code))
    }

    private init(version: ProtocolVersion, optionalRequestID: UUID?, serviceInstanceID: UUID,
                 sequence: UInt64, outcome: HealthOutcome) {
        self.version = version
        requestID = optionalRequestID
        self.serviceInstanceID = serviceInstanceID
        self.sequence = sequence
        self.outcome = outcome
    }

    private enum CodingKeys: String, CodingKey { case version, requestID, serviceInstanceID, sequence, outcome }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(ProtocolVersion.self, forKey: .version)
        let requestID = try container.decodeIfPresent(UUID.self, forKey: .requestID)
        let serviceInstanceID = try container.decode(UUID.self, forKey: .serviceInstanceID)
        let sequence = try container.decode(UInt64.self, forKey: .sequence)
        let outcome = try container.decode(HealthOutcome.self, forKey: .outcome)
        if requestID == nil {
            guard case .failure(let code) = outcome, code.permitsUnidentifiedRequest else {
                throw HelperProtocolError.invalidRequest
            }
        }
        self.init(version: version, optionalRequestID: requestID, serviceInstanceID: serviceInstanceID,
                  sequence: sequence, outcome: outcome)
    }
}

public enum HealthCodec {
    public static func encodeRequest(_ request: HealthRequest) throws -> Data { try HelperMessageCodec.encodeMessage(request) }
    public static func encodeReply(_ reply: HealthReply) throws -> Data { try HelperMessageCodec.encodeMessage(reply) }
    public static func decodeRequest(_ data: Data) throws -> HealthRequest { try HelperMessageCodec.decodeMessage(data) }
    public static func decodeReply(_ data: Data) throws -> HealthReply { try HelperMessageCodec.decodeMessage(data) }
}
