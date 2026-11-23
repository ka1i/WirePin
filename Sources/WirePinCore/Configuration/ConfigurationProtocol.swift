import Foundation

public enum ConfigurationLimits {
    public static let maximumConfigurations = 256
    public static let maximumAddressPreview = 8
}

public enum ConfigurationFailureCode: String, Codable, Sendable, Error {
    case invalidRequest, unsupportedVersion, unsupportedAction, messageTooLarge
    case deadlineExpired, deadlineOutOfRange, bootSessionMismatch, requestIDConflict, capacityExceeded
    case invalidConfiguration, nameConflict, displayNameConflict, storageUnavailable, unconfirmed, unauthorized
    case configurationConflict, notFound

    public init(_ error: HelperProtocolError) {
        self = Self(rawValue: error.rawValue) ?? .invalidRequest
    }
}

public enum ConfigurationOperation: Equatable, Sendable, Codable {
    case list
    case importConfiguration(InterfaceName, Data, displayName: ConfigurationDisplayName)
    case details(InterfaceName)
    case readSource(InterfaceName)
    case rename(InterfaceName, displayName: ConfigurationDisplayName, expectedRevision: String)
    case save(InterfaceName, source: Data, expectedRevision: String)
    case delete(InterfaceName, expectedRevision: String)

    public var isMutation: Bool {
        switch self {
        case .list, .details, .readSource: false
        case .importConfiguration, .rename, .save, .delete: true
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case kind, interfaceName, source, displayName, expectedRevision }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try fields.decode(String.self, forKey: .kind)
        let expectedKeys: Set<CodingKeys>
        switch kind {
        case "list": expectedKeys = [.kind]
        case "details", "readSource": expectedKeys = [.kind, .interfaceName]
        case "import": expectedKeys = [.kind, .interfaceName, .source, .displayName]
        case "rename": expectedKeys = [.kind, .interfaceName, .displayName, .expectedRevision]
        case "save": expectedKeys = [.kind, .interfaceName, .source, .expectedRevision]
        case "delete": expectedKeys = [.kind, .interfaceName, .expectedRevision]
        default: throw HelperProtocolError.unsupportedAction
        }
        guard Set(fields.allKeys) == expectedKeys else { throw HelperProtocolError.invalidRequest }
        if kind == "list" { self = .list; return }
        let name = try fields.decode(InterfaceName.self, forKey: .interfaceName)
        var source = Data()
        if expectedKeys.contains(.source) {
            source = try fields.decode(Data.self, forKey: .source)
            guard source.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.messageTooLarge }
        }
        var revision = ""
        if expectedKeys.contains(.expectedRevision) {
            revision = try fields.decode(String.self, forKey: .expectedRevision)
            guard ConfigurationRevision.isValid(revision) else { throw HelperProtocolError.invalidRequest }
        }
        switch kind {
        case "details": self = .details(name)
        case "readSource": self = .readSource(name)
        case "import": self = .importConfiguration(name, source, displayName: try fields.decode(ConfigurationDisplayName.self, forKey: .displayName))
        case "rename": self = .rename(name, displayName: try fields.decode(ConfigurationDisplayName.self, forKey: .displayName), expectedRevision: revision)
        case "save": self = .save(name, source: source, expectedRevision: revision)
        case "delete": self = .delete(name, expectedRevision: revision)
        default: throw HelperProtocolError.unsupportedAction
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        func encodeName(_ name: InterfaceName, kind: String) throws {
            try fields.encode(kind, forKey: .kind)
            try fields.encode(name, forKey: .interfaceName)
        }
        func encodeSource(_ source: Data) throws {
            guard source.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.messageTooLarge }
            try fields.encode(source, forKey: .source)
        }
        func encodeRevision(_ revision: String) throws {
            guard ConfigurationRevision.isValid(revision) else { throw HelperProtocolError.invalidRequest }
            try fields.encode(revision, forKey: .expectedRevision)
        }
        switch self {
        case .list: try fields.encode("list", forKey: .kind)
        case .details(let name): try encodeName(name, kind: "details")
        case .readSource(let name): try encodeName(name, kind: "readSource")
        case .importConfiguration(let name, let source, let displayName):
            try encodeName(name, kind: "import"); try encodeSource(source)
            try fields.encode(displayName, forKey: .displayName)
        case .rename(let name, let displayName, let revision):
            try encodeName(name, kind: "rename"); try encodeRevision(revision)
            try fields.encode(displayName, forKey: .displayName)
        case .save(let name, let source, let revision):
            try encodeName(name, kind: "save"); try encodeSource(source); try encodeRevision(revision)
        case .delete(let name, let revision):
            try encodeName(name, kind: "delete"); try encodeRevision(revision)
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
    case imported(StoredConfiguration)
    case details(ConfigurationDetails)
    case source(ConfigurationSource)
    case renamed(StoredConfiguration)
    case saved(StoredConfiguration)
    case deleted(InterfaceName)
    case failure(ConfigurationFailureCode)

    private enum CodingKeys: String, CodingKey, CaseIterable { case kind, list, imported, details, source, renamed, saved, deleted, failure }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try fields.decode(String.self, forKey: .kind)
        let payload = CodingKeys.allCases.filter { $0 != .kind && fields.contains($0) }
        guard payload.count == 1 else { throw HelperProtocolError.invalidRequest }
        switch (kind, payload[0]) {
        case ("listed", .list): self = .listed(try fields.decode(ConfigurationList.self, forKey: .list))
        case ("imported", .imported): self = .imported(try fields.decode(StoredConfiguration.self, forKey: .imported))
        case ("details", .details): self = .details(try fields.decode(ConfigurationDetails.self, forKey: .details))
        case ("source", .source): self = .source(try fields.decode(ConfigurationSource.self, forKey: .source))
        case ("renamed", .renamed): self = .renamed(try fields.decode(StoredConfiguration.self, forKey: .renamed))
        case ("saved", .saved): self = .saved(try fields.decode(StoredConfiguration.self, forKey: .saved))
        case ("deleted", .deleted): self = .deleted(try fields.decode(InterfaceName.self, forKey: .deleted))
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
        case .source(let source): try fields.encode("source", forKey: .kind); try fields.encode(source, forKey: .source)
        case .renamed(let record): try fields.encode("renamed", forKey: .kind); try fields.encode(record, forKey: .renamed)
        case .saved(let record): try fields.encode("saved", forKey: .kind); try fields.encode(record, forKey: .saved)
        case .deleted(let name): try fields.encode("deleted", forKey: .kind); try fields.encode(name, forKey: .deleted)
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
