
public struct ParsedConfiguration: Sendable {
    public let interface: WireGuardInterfaceConfiguration
    public let peers: [WireGuardPeerConfiguration]
    public let summary: ConfigurationSummary

    init(interface: WireGuardInterfaceConfiguration, peers: [WireGuardPeerConfiguration], publicKey: WireGuardPublicKey) {
        self.interface = interface
        self.peers = peers
        summary = ConfigurationSummary(
            interfacePublicKey: publicKey, addresses: interface.addresses, dns: interface.dns,
            listenPort: interface.listenPort, mtu: interface.mtu,
            peers: peers.map {
                ConfigurationSummary.Peer(publicKey: $0.publicKey, allowedIPs: $0.allowedIPs,
                                          endpoint: $0.endpoint, persistentKeepalive: $0.persistentKeepalive)
            }
        )
    }
}

public struct WireGuardInterfaceConfiguration: Sendable {
    public let privateKey: WireGuardPrivateKey
    public let addresses: [InterfaceAddress]
    public let dns: [IPAddress]
    public let listenPort: UInt16?
    public let mtu: UInt16?
}

public struct WireGuardPeerConfiguration: Sendable {
    public let publicKey: WireGuardPublicKey
    public let presharedKey: WireGuardPresharedKey?
    public let allowedIPs: [IPNetworkPrefix]
    public let endpoint: WireGuardEndpoint?
    public let persistentKeepalive: UInt16?
}

public struct ConfigurationSummary: Sendable {
    public struct Peer: Sendable {
        public let publicKey: WireGuardPublicKey
        public let allowedIPs: [IPNetworkPrefix]
        public let endpoint: WireGuardEndpoint?
        public let persistentKeepalive: UInt16?
    }

    public let interfacePublicKey: WireGuardPublicKey
    public let addresses: [InterfaceAddress]
    public let dns: [IPAddress]
    public let listenPort: UInt16?
    public let mtu: UInt16?
    public let peers: [Peer]
}
