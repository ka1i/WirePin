
public struct ConfigurationParseError: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Code: String, Sendable {
        case inputTooLarge, invalidEncoding, containsNUL, invalidSyntax
        case unsupportedSection, unsupportedField, missingInterface, multipleInterfaces
        case missingRequiredField, duplicateField, invalidValue, invalidPeerCount
        case duplicatePeerKey, conflictingNetwork, keyDerivationFailed
    }

    public enum Location: Equatable, Sendable { case document, line(Int) }
    public enum Section: Equatable, Sendable { case interface, peer(Int) }
    public enum Field: String, CaseIterable, Sendable {
        case privateKey = "PrivateKey", address = "Address", dns = "DNS", listenPort = "ListenPort", mtu = "MTU"
        case publicKey = "PublicKey", presharedKey = "PresharedKey", allowedIPs = "AllowedIPs"
        case endpoint = "Endpoint", persistentKeepalive = "PersistentKeepalive"

        static func matching(_ name: Substring) -> Self? {
            guard name.utf8.allSatisfy({ $0 < 128 }) else { return nil }
            return switch name.lowercased() {
            case "privatekey": .privateKey
            case "address": .address
            case "dns": .dns
            case "listenport": .listenPort
            case "mtu": .mtu
            case "publickey": .publicKey
            case "presharedkey": .presharedKey
            case "allowedips": .allowedIPs
            case "endpoint": .endpoint
            case "persistentkeepalive": .persistentKeepalive
            default: nil
            }
        }

        var isList: Bool { self == .address || self == .dns || self == .allowedIPs }
        var isInterface: Bool {
            switch self {
            case .privateKey, .address, .dns, .listenPort, .mtu: true
            default: false
            }
        }
    }

    public let code: Code
    public let location: Location
    public let section: Section?
    public let field: Field?

    init(_ code: Code, at location: Location, section: Section? = nil, field: Field? = nil) {
        self.code = code; self.location = location; self.section = section; self.field = field
    }

    public var description: String {
        var parts = [code.rawValue]
        switch location {
        case .document: parts.append("document")
        case .line(let number): parts.append("line \(number)")
        }
        switch section {
        case .interface: parts.append("Interface")
        case .peer(let index): parts.append("Peer \(index)")
        case nil: break
        }
        if let field { parts.append(field.rawValue) }
        return parts.joined(separator: " · ")
    }
    public var debugDescription: String { description }
}
