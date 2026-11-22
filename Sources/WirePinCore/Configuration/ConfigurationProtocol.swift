import Foundation

public enum ConfigurationLimits {
    public static let maximumConfigurations = 256
    public static let maximumAddressPreview = 8
}

public enum ConfigurationFailureCode: String, Codable, Sendable, Error {
    case invalidRequest, unsupportedVersion, unsupportedAction, messageTooLarge
    case deadlineExpired, deadlineOutOfRange, bootSessionMismatch, requestIDConflict, capacityExceeded
    case invalidConfiguration, nameConflict, displayNameConflict, storageUnavailable, unconfirmed, unauthorized, notFound

    public init(_ error: HelperProtocolError) {
        self = Self(rawValue: error.rawValue) ?? .invalidRequest
    }
}

public enum ConfigurationOperation: Equatable, Sendable, Codable {
    case list
    case details(InterfaceName)
    case importConfiguration(InterfaceName, Data, displayName: ConfigurationDisplayName)

    private enum CodingKeys: String, CodingKey { case kind, interfaceName, source, displayName }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        switch try fields.decode(String.self, forKey: .kind) {
        case "list":
            guard !fields.contains(.interfaceName), !fields.contains(.source), !fields.contains(.displayName) else { throw HelperProtocolError.invalidRequest }
            self = .list
        case "details":
            guard !fields.contains(.source), !fields.contains(.displayName) else { throw HelperProtocolError.invalidRequest }
            self = .details(try fields.decode(InterfaceName.self, forKey: .interfaceName))
        case "import":
            let name = try fields.decode(InterfaceName.self, forKey: .interfaceName)
            let source = try fields.decode(Data.self, forKey: .source)
            let displayName = try fields.decode(ConfigurationDisplayName.self, forKey: .displayName)
            guard source.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.messageTooLarge }
            self = .importConfiguration(name, source, displayName: displayName)
        default: throw HelperProtocolError.unsupportedAction
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .list: try fields.encode("list", forKey: .kind)
        case .details(let name):
            try fields.encode("details", forKey: .kind)
            try fields.encode(name, forKey: .interfaceName)
        case .importConfiguration(let name, let source, let displayName):
            guard source.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.messageTooLarge }
            try fields.encode("import", forKey: .kind)
            try fields.encode(name, forKey: .interfaceName)
            try fields.encode(source, forKey: .source)
            try fields.encode(displayName, forKey: .displayName)
        }
    }
}

public struct ConfigurationRequest: Codable, Equatable, Sendable {
    public let version: ProtocolVersion
    public let requestID: UUID
    public let deadline: RequestDeadline
    public let operation: ConfigurationOperation

    public init(requestID: UUID, deadline: RequestDeadline, operation: ConfigurationOperation, version: ProtocolVersion = .current) {
        self.version = version; self.requestID = requestID; self.deadline = deadline; self.operation = operation
    }
}

public enum ConfigurationOutcome: Codable, Equatable, Sendable {
    case listed(ConfigurationList)
    case details(ConfigurationDetails)
    case imported(StoredConfiguration)
    case failure(ConfigurationFailureCode)

    private enum CodingKeys: String, CodingKey, CaseIterable { case kind, list, imported, details, failure }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try fields.decode(String.self, forKey: .kind)
        let payload = CodingKeys.allCases.filter { $0 != .kind && fields.contains($0) }
        guard payload.count == 1 else { throw HelperProtocolError.invalidRequest }
        switch (kind, payload[0]) {
        case ("listed", .list): self = .listed(try fields.decode(ConfigurationList.self, forKey: .list))
        case ("imported", .imported): self = .imported(try fields.decode(StoredConfiguration.self, forKey: .imported))
        case ("details", .details): self = .details(try fields.decode(ConfigurationDetails.self, forKey: .details))
        case ("failure", .failure): self = .failure(try fields.decode(ConfigurationFailureCode.self, forKey: .failure))
        default: throw HelperProtocolError.invalidRequest
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .listed(let list): try fields.encode("listed", forKey: .kind); try fields.encode(list, forKey: .list)
        case .imported(let record): try fields.encode("imported", forKey: .kind); try fields.encode(record, forKey: .imported)
        case .details(let details): try fields.encode("details", forKey: .kind); try fields.encode(details, forKey: .details)
        case .failure(let code): try fields.encode("failure", forKey: .kind); try fields.encode(code, forKey: .failure)
        }
    }
}

public struct ConfigurationReply: Codable, Equatable, Sendable {
    public let version: ProtocolVersion
    public let requestID: UUID?
    public let serviceInstanceID: UUID
    public let sequence: UInt64
    public let outcome: ConfigurationOutcome

    public init(requestID: UUID?, serviceInstanceID: UUID, sequence: UInt64, outcome: ConfigurationOutcome) {
        version = .current; self.requestID = requestID; self.serviceInstanceID = serviceInstanceID
        self.sequence = sequence; self.outcome = outcome
    }
}

public enum ConfigurationCodec {
    public static func encodeRequest(_ request: ConfigurationRequest) throws -> Data { try HelperMessageCodec.encodeMessage(request) }
    public static func encodeReply(_ reply: ConfigurationReply) throws -> Data { try HelperMessageCodec.encodeMessage(reply) }
    public static func decodeRequest(_ data: Data) throws -> ConfigurationRequest { try HelperMessageCodec.decodeMessage(data) }
    public static func decodeReply(_ data: Data) throws -> ConfigurationReply { try HelperMessageCodec.decodeMessage(data) }
}
