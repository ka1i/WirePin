import Foundation

/// Canonical execution bytes for wg-quick. User-editable source and its revision remain unchanged.
public enum ConfigurationRuntimeSource {
    public static func render(_ source: Data) throws -> Data {
        let parsed = try ConfigurationParser.parse(source)
        let interface = parsed.interface
        var lines = ["[Interface]", "PrivateKey = " + interface.privateKey.base64EncodedString]
        if !interface.addresses.isEmpty {
            lines.append("Address = " + interface.addresses.map { "\($0.address.stringRepresentation)/\($0.prefixLength)" }.joined(separator: ", "))
        }
        if !interface.dns.isEmpty { lines.append("DNS = " + interface.dns.map(\.stringRepresentation).joined(separator: ", ")) }
        if let port = interface.listenPort { lines.append("ListenPort = \(port)") }
        if let mtu = interface.mtu { lines.append("MTU = \(mtu)") }
        for peer in parsed.peers {
            lines += ["", "[Peer]", "PublicKey = " + peer.publicKey.base64EncodedString]
            if let key = peer.presharedKey { lines.append("PresharedKey = " + key.base64EncodedString) }
            if !peer.allowedIPs.isEmpty {
                lines.append("AllowedIPs = " + peer.allowedIPs.map { "\($0.networkAddress.stringRepresentation)/\($0.prefixLength)" }.joined(separator: ", "))
            }
            if let endpoint = peer.endpoint { lines.append("Endpoint = " + endpoint.stringRepresentation) }
            if let keepalive = peer.persistentKeepalive { lines.append("PersistentKeepalive = \(keepalive)") }
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}
