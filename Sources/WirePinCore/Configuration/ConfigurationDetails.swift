import Foundation

/// Complete public configuration data. Private and preshared keys never enter this DTO.
public struct ConfigurationDetails: Codable, Equatable, Sendable {
    public struct Peer: Codable, Equatable, Sendable {
        public let publicKey: String
        public let endpoint: String?
        public let allowedIPs: [String]
        public let persistentKeepalive: UInt16?
    }

    public let configuration: StoredConfiguration
    public let addresses: [String]
    public let dns: [String]
    public let listenPort: UInt16?
    public let mtu: UInt16?
    public let peers: [Peer]

    public init(interfaceName: InterfaceName, displayName: ConfigurationDisplayName? = nil, source: Data) throws {
        configuration = try StoredConfiguration(interfaceName: interfaceName, displayName: displayName, source: source)
        let summary = try ConfigurationParser.parse(source).summary
        addresses = summary.addresses.map { "\($0.address.stringRepresentation)/\($0.prefixLength)" }
        dns = summary.dns.map(\.stringRepresentation)
        listenPort = summary.listenPort
        mtu = summary.mtu
        peers = summary.peers.map {
            Peer(publicKey: $0.publicKey.base64EncodedString, endpoint: $0.endpoint?.stringRepresentation,
                 allowedIPs: $0.allowedIPs.map { "\($0.networkAddress.stringRepresentation)/\($0.prefixLength)" },
                 persistentKeepalive: $0.persistentKeepalive)
        }
    }

    private enum CodingKeys: String, CodingKey { case configuration, addresses, dns, listenPort, mtu, peers }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        configuration = try fields.decode(StoredConfiguration.self, forKey: .configuration)
        addresses = try fields.decode([String].self, forKey: .addresses)
        dns = try fields.decode([String].self, forKey: .dns)
        listenPort = try fields.decodeIfPresent(UInt16.self, forKey: .listenPort)
        mtu = try fields.decodeIfPresent(UInt16.self, forKey: .mtu)
        peers = try fields.decode([Peer].self, forKey: .peers)
        guard addresses.count == configuration.addressCount, peers.count == configuration.peerCount,
              Array(addresses.prefix(ConfigurationLimits.maximumAddressPreview)) == configuration.addressPreview,
              dns.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.invalidRequest }
        for address in addresses { _ = try InterfaceAddress(address) }
        for address in dns { _ = try IPAddress(address) }
        for peer in peers {
            _ = try WireGuardPublicKey(base64Encoded: peer.publicKey)
            if let endpoint = peer.endpoint { _ = try WireGuardEndpoint(endpoint) }
            guard peer.allowedIPs.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.invalidRequest }
            for network in peer.allowedIPs { _ = try IPNetworkPrefix(network) }
        }
    }
}

/// Bounded UTF-8 source for editing, including malformed configurations.
/// Syntax validation belongs to saves and executable snapshots, not raw reads.
public struct ConfigurationSource: Codable, Equatable, Sendable {
    public let interfaceName: InterfaceName
    public let source: Data
    public let revision: String

    public init(interfaceName: InterfaceName, source: Data) throws {
        guard source.count <= ConfigurationParser.maximumBytes else { throw HelperProtocolError.messageTooLarge }
        guard String(validating: source, as: UTF8.self) != nil else {
            throw ConfigurationParseError(.invalidEncoding, at: .document)
        }
        self.interfaceName = interfaceName
        self.source = source
        revision = ConfigurationRevision.digest(source)
    }

    private enum CodingKeys: String, CodingKey { case interfaceName, source, revision }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(interfaceName: fields.decode(InterfaceName.self, forKey: .interfaceName), source: fields.decode(Data.self, forKey: .source))
        guard revision == (try fields.decode(String.self, forKey: .revision)) else { throw HelperProtocolError.invalidRequest }
    }
}
