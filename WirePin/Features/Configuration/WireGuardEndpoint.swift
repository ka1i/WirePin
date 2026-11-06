import Darwin

public struct WireGuardEndpoint: Sendable {
    public let host: String
    public let ipAddress: IPAddress?
    public let port: UInt16

    public init(_ text: String) throws {
        let host: String
        let portText: Substring
        let address: IPAddress?
        if text.hasPrefix("[") {
            guard let closing = text.firstIndex(of: "]"),
                  text.index(after: closing) < text.endIndex, text[text.index(after: closing)] == ":" else {
                throw ConfigurationNetworkValueError.invalidEndpoint
            }
            host = String(text[text.index(after: text.startIndex)..<closing])
            portText = text[text.index(closing, offsetBy: 2)...]
            guard let parsed = try? IPAddress(host), parsed.family == .ipv6 else {
                throw ConfigurationNetworkValueError.invalidEndpoint
            }
            address = parsed
        } else {
            guard let colon = text.firstIndex(of: ":") else { throw ConfigurationNetworkValueError.invalidEndpoint }
            host = String(text[..<colon])
            portText = text[text.index(after: colon)...]
            if let parsed = try? IPAddress(host), parsed.family == .ipv4 {
                address = parsed
            } else {
                guard validHostname(host) else { throw ConfigurationNetworkValueError.invalidEndpoint }
                address = nil
            }
        }
        guard !portText.isEmpty, portText.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = UInt16(portText), port > 0 else {
            throw ConfigurationNetworkValueError.invalidEndpoint
        }
        self.host = host
        self.ipAddress = address
        self.port = port
    }

    public var stringRepresentation: String {
        if let ipAddress {
            let literal = ipAddress.stringRepresentation
            return ipAddress.family == .ipv6 ? "[\(literal)]:\(port)" : "\(literal):\(port)"
        }
        return "\(host):\(port)"
    }
}

private func validHostname(_ host: String) -> Bool {
    guard !host.isEmpty,
          !host.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) else { return false }
    let name = host.hasSuffix(".") ? host.dropLast() : host[...]
    guard !name.isEmpty, name.utf8.count <= 253 else { return false }
    guard name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
        !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
        label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }) else { return false }
    var numericAddress = in_addr()
    return host.withCString { inet_aton($0, &numericAddress) == 0 }
}
