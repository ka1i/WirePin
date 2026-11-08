import Darwin

public enum ConfigurationNetworkValueError: Error, Equatable, Sendable {
    case invalidAddress, invalidPrefix, invalidEndpoint
}

public struct IPAddress: Hashable, Sendable {
    public enum Family: Sendable { case ipv4, ipv6 }
    public let family: Family
    private let bytes: [UInt8]

    public init(_ text: String) throws {
        guard !text.isEmpty, text.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 46 || $0 == 58
        }) else { throw ConfigurationNetworkValueError.invalidAddress }
        let family: Family = text.contains(":") ? .ipv6 : .ipv4
        if text.contains(".") {
            let literal = text.split(separator: ":", omittingEmptySubsequences: false).last!
            let octets = literal.split(separator: ".", omittingEmptySubsequences: false)
            guard octets.count == 4, octets.allSatisfy({ octet in
                !octet.isEmpty && (octet.count == 1 || octet.first != "0") &&
                octet.utf8.allSatisfy({ (48...57).contains($0) }) && UInt8(octet) != nil
            }) else { throw ConfigurationNetworkValueError.invalidAddress }
        }
        var bytes = [UInt8](repeating: 0, count: family == .ipv4 ? 4 : 16)
        let status = text.withCString { source in
            bytes.withUnsafeMutableBytes { inet_pton(family == .ipv4 ? AF_INET : AF_INET6, source, $0.baseAddress!) }
        }
        guard status == 1 else { throw ConfigurationNetworkValueError.invalidAddress }
        self.family = family
        self.bytes = bytes
    }

    public var stringRepresentation: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let result = bytes.withUnsafeBytes { source in
            inet_ntop(family == .ipv4 ? AF_INET : AF_INET6, source.baseAddress!, &buffer, socklen_t(buffer.count))
        }
        precondition(result != nil, "Validated IP representation could not be formatted")
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    var maximumPrefixLength: UInt8 { family == .ipv4 ? 32 : 128 }

    func masked(to prefixLength: UInt8) -> IPAddress {
        precondition(prefixLength <= maximumPrefixLength)
        if prefixLength == maximumPrefixLength { return self }
        if prefixLength == 0 { return IPAddress(family: family, bytes: [UInt8](repeating: 0, count: bytes.count)) }
        var network = bytes
        for index in network.indices {
            let bits = min(8, max(0, Int(prefixLength) - index * 8))
            network[index] &= UInt8.max << (8 - bits)
        }
        return IPAddress(family: family, bytes: network)
    }

    private init(family: Family, bytes: [UInt8]) {
        self.family = family
        self.bytes = bytes
    }
}
