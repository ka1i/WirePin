import CryptoKit
import Foundation

public enum ConfigurationRevision {
    public static func isValid(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public static func digest(_ source: Data) -> String { SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined() }
}

/// Identity and optimistic-concurrency token for a file, independent of its syntax.
public struct ConfigurationReference: Codable, Equatable, Identifiable, Sendable {
    public var id: String { interfaceName.value }
    public let interfaceName: InterfaceName
    public let displayName: ConfigurationDisplayName
    public let revision: String

    public init(interfaceName: InterfaceName, displayName: ConfigurationDisplayName? = nil, revision: String) throws {
        guard ConfigurationRevision.isValid(revision) else { throw HelperProtocolError.invalidRequest }
        self.interfaceName = interfaceName
        self.displayName = try displayName ?? ConfigurationDisplayName(interfaceName.value)
        self.revision = revision
    }

    fileprivate init(_ configuration: StoredConfiguration) {
        interfaceName = configuration.interfaceName
        displayName = configuration.displayName
        revision = configuration.revision
    }

    private enum CodingKeys: String, CodingKey { case interfaceName, displayName, revision }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(interfaceName: fields.decode(InterfaceName.self, forKey: .interfaceName),
                      displayName: fields.decode(ConfigurationDisplayName.self, forKey: .displayName),
                      revision: fields.decode(String.self, forKey: .revision))
    }
}

/// A bounded public summary: all addresses remain in the file; only a preview crosses XPC.
/// Private and preshared keys never appear in this value.
public struct StoredConfiguration: Codable, Equatable, Identifiable, Sendable {
    public var id: String { interfaceName.value }
    public let interfaceName: InterfaceName
    public let displayName: ConfigurationDisplayName
    public let publicKey: String
    public let addressPreview: [String]
    public let addressCount: Int
    public let peerCount: Int
    public let revision: String
    public var reference: ConfigurationReference { ConfigurationReference(self) }

    public init(interfaceName: InterfaceName, displayName: ConfigurationDisplayName? = nil, source: Data) throws {
        let parsed = try ConfigurationParser.parse(source)
        self.interfaceName = interfaceName
        self.displayName = try displayName ?? ConfigurationDisplayName(interfaceName.value)
        publicKey = parsed.summary.interfacePublicKey.base64EncodedString
        addressCount = parsed.summary.addresses.count
        addressPreview = parsed.summary.addresses.prefix(ConfigurationLimits.maximumAddressPreview).map { "\($0.address.stringRepresentation)/\($0.prefixLength)" }
        peerCount = parsed.summary.peers.count
        revision = ConfigurationRevision.digest(source)
    }

    private enum CodingKeys: String, CodingKey { case interfaceName, displayName, publicKey, addressPreview, addressCount, peerCount, revision }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        interfaceName = try fields.decode(InterfaceName.self, forKey: .interfaceName)
        displayName = try fields.decode(ConfigurationDisplayName.self, forKey: .displayName)
        publicKey = try fields.decode(String.self, forKey: .publicKey)
        _ = try WireGuardPublicKey(base64Encoded: publicKey)
        addressPreview = try fields.decode([String].self, forKey: .addressPreview)
        addressCount = try fields.decode(Int.self, forKey: .addressCount)
        guard (0...ConfigurationParser.maximumBytes).contains(addressCount),
              addressPreview.count == min(addressCount, ConfigurationLimits.maximumAddressPreview) else { throw HelperProtocolError.invalidRequest }
        for address in addressPreview { _ = try InterfaceAddress(address) }
        peerCount = try fields.decode(Int.self, forKey: .peerCount)
        revision = try fields.decode(String.self, forKey: .revision)
        guard (1...ConfigurationParser.maximumPeers).contains(peerCount), revision.utf8.count == 64,
              revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw HelperProtocolError.invalidRequest
        }
    }
}

/// A failed row never exposes raw source or diagnostics. A repair reference is present only
/// when the helper safely read a canonical file as bounded UTF-8 text.
public struct UnavailableConfiguration: Codable, Equatable, Identifiable, Sendable {
    public var id: String { fileName }
    public let fileName: String
    public let failure: ConfigurationFailureCode
    public let repairReference: ConfigurationReference?

    public init(fileName: String, failure: ConfigurationFailureCode, repairReference: ConfigurationReference? = nil) throws {
        guard !fileName.isEmpty, fileName.utf8.count <= 255, !fileName.contains("/"),
              !fileName.contains("\0"), fileName.lowercased().hasSuffix(".conf"),
              failure == .invalidConfiguration || failure == .storageUnavailable else { throw HelperProtocolError.invalidRequest }
        if let repairReference {
            guard failure == .invalidConfiguration, fileName == repairReference.interfaceName.value + ".conf" else {
                throw HelperProtocolError.invalidRequest
            }
        }
        self.fileName = fileName
        self.failure = failure
        self.repairReference = repairReference
    }

    private enum CodingKeys: String, CodingKey { case fileName, failure, repairReference }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(fileName: fields.decode(String.self, forKey: .fileName), failure: fields.decode(ConfigurationFailureCode.self, forKey: .failure),
                      repairReference: fields.decodeIfPresent(ConfigurationReference.self, forKey: .repairReference))
    }
}

public struct ConfigurationList: Codable, Equatable, Sendable {
    public let configurations: [StoredConfiguration]
    public let unavailableCount: Int
    public let unavailableConfigurations: [UnavailableConfiguration]

    private enum CodingKeys: String, CodingKey { case configurations, unavailableCount, unavailableConfigurations }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        configurations = try fields.decode([StoredConfiguration].self, forKey: .configurations)
        unavailableCount = try fields.decode(Int.self, forKey: .unavailableCount)
        unavailableConfigurations = try fields.decodeIfPresent([UnavailableConfiguration].self, forKey: .unavailableConfigurations) ?? []
        guard configurations.count <= ConfigurationLimits.maximumConfigurations,
              unavailableCount >= 0, unavailableCount <= ConfigurationLimits.maximumConfigurations - configurations.count,
              unavailableConfigurations.count <= unavailableCount,
              Set(unavailableConfigurations.map(\.fileName)).count == unavailableConfigurations.count,
              Set(configurations.map { $0.interfaceName.value.lowercased() }).count == configurations.count else { throw HelperProtocolError.invalidRequest }
    }

    public init(configurations: [StoredConfiguration], unavailableCount: Int = 0, unavailableConfigurations: [UnavailableConfiguration] = []) {
        self.configurations = configurations
        self.unavailableCount = max(unavailableCount, unavailableConfigurations.count)
        self.unavailableConfigurations = unavailableConfigurations
    }
}
