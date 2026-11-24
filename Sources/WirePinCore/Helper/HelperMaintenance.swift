import Foundation

public enum HelperMaintenanceOperation: String, Codable, CaseIterable, Sendable {
    case inspect, repair, restart, uninstall
}

public enum HelperInstallationCondition: String, Codable, Sendable {
    case absent, installed, needsRepair, unknown
}

public enum HelperRegistration: String, Codable, Sendable {
    case registered, absent, unknown
}

/// Installation lifecycle events remain separate from redacted runtime command diagnostics.
public enum HelperDiagnosticEvent: String, Codable, Sendable {
    case started, startupRejected, installed, repaired, restarted, uninstalled, failed
}

public struct HelperDiagnosticReport: Codable, Equatable, Sendable {
    public let installation: HelperInstallationCondition
    public let registration: HelperRegistration
    public let identityMatches: Bool?
    public let installedRevision: String?
    public let events: [HelperDiagnosticEvent]
    public let runtimeVersions: WireGuardRuntimeVersions?
    public let runningInterfaces: [InterfaceName]?
    public let commands: [CommandDiagnostic]

    public init(installation: HelperInstallationCondition, registration: HelperRegistration,
                identityMatches: Bool? = nil, installedRevision: String? = nil, events: [HelperDiagnosticEvent] = [], runtimeVersions: WireGuardRuntimeVersions? = nil, runningInterfaces: [InterfaceName]? = nil, commands: [CommandDiagnostic] = []) {
        self.installation = installation
        self.registration = registration
        self.identityMatches = identityMatches
        self.installedRevision = installedRevision
        self.events = Array(events.suffix(32))
        self.runtimeVersions = runtimeVersions
        self.runningInterfaces = runningInterfaces
        self.commands = Array(commands.suffix(4))
    }

    private enum CodingKeys: String, CodingKey { case installation, registration, identityMatches, installedRevision, events, runtimeVersions, runningInterfaces, commands }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        installation = try fields.decode(HelperInstallationCondition.self, forKey: .installation)
        registration = try fields.decode(HelperRegistration.self, forKey: .registration)
        identityMatches = try fields.decodeIfPresent(Bool.self, forKey: .identityMatches)
        installedRevision = try fields.decodeIfPresent(String.self, forKey: .installedRevision)
        events = try fields.decode([HelperDiagnosticEvent].self, forKey: .events)
        runtimeVersions = try fields.decodeIfPresent(WireGuardRuntimeVersions.self, forKey: .runtimeVersions)
        runningInterfaces = try fields.decodeIfPresent([InterfaceName].self, forKey: .runningInterfaces)
        commands = try fields.decodeIfPresent([CommandDiagnostic].self, forKey: .commands) ?? []
        guard commands.count <= 4, (runningInterfaces?.count ?? 0) <= ConfigurationLimits.maximumConfigurations else { throw HelperProtocolError.invalidRequest }
        guard events.count <= 32, installedRevision.map({ value in
            value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }) ?? true else { throw HelperProtocolError.invalidRequest }
    }
}

public struct HelperMaintenanceRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let operation: HelperMaintenanceOperation
    public let authorization: FirstInstallRequest

    public init(operation: HelperMaintenanceOperation, authorization: FirstInstallRequest) {
        schemaVersion = 1
        self.operation = operation
        self.authorization = authorization
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, operation, authorization }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .schemaVersion) == 1 else { throw HelperProtocolError.unsupportedVersion }
        self.init(operation: try fields.decode(HelperMaintenanceOperation.self, forKey: .operation),
                  authorization: try fields.decode(FirstInstallRequest.self, forKey: .authorization))
    }
}

public enum HelperMaintenanceOutcome: String, Codable, Sendable {
    case completed, rejected, busy, failed, unconfirmed, rollbackIncomplete
}

public struct HelperMaintenanceReceipt: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let operation: HelperMaintenanceOperation
    public let outcome: HelperMaintenanceOutcome
    public let report: HelperDiagnosticReport?

    public init(requestID: UUID, operation: HelperMaintenanceOperation, outcome: HelperMaintenanceOutcome,
                report: HelperDiagnosticReport? = nil) {
        self.requestID = requestID
        self.operation = operation
        self.outcome = outcome
        self.report = report
    }
}

/// The administrator command has its own small, bounded envelope; the XPC schema is unchanged.
public enum HelperMaintenanceCodec {
    public static let maximumBytes = 16_384

    public static func encodeRequest(_ value: HelperMaintenanceRequest) throws -> Data { try encode(value) }
    public static func decodeRequest(_ data: Data) throws -> HelperMaintenanceRequest { try decode(data) }
    public static func encodeReceipt(_ value: HelperMaintenanceReceipt) throws -> Data { try encode(value) }
    public static func decodeReceipt(_ data: Data) throws -> HelperMaintenanceReceipt { try decode(data) }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let data = try HelperMessageCodec.encodeMessage(value)
        guard data.count <= maximumBytes else { throw HelperProtocolError.messageTooLarge }
        return data
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        guard data.count <= maximumBytes else { throw HelperProtocolError.messageTooLarge }
        return try HelperMessageCodec.decodeMessage(data)
    }
}
