
public struct InterfaceAddress: Hashable, Sendable {
    public let address: IPAddress
    public let prefixLength: UInt8

    public init(_ text: String) throws {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let address = try? IPAddress(String(parts[0])) else {
            throw ConfigurationNetworkValueError.invalidPrefix
        }
        self.address = address
        prefixLength = parts.count == 1 ? address.maximumPrefixLength : try validatedPrefix(parts[1], address: address)
    }
}

public struct IPNetworkPrefix: Hashable, Sendable {
    public let networkAddress: IPAddress
    public let prefixLength: UInt8

    public init(_ text: String) throws {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = try? IPAddress(String(parts[0])) else {
            throw ConfigurationNetworkValueError.invalidPrefix
        }
        prefixLength = try validatedPrefix(parts[1], address: address)
        networkAddress = address.masked(to: prefixLength)
    }
}

private func validatedPrefix(_ text: Substring, address: IPAddress) throws -> UInt8 {
    guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
          let prefix = UInt8(text), prefix <= address.maximumPrefixLength else {
        throw ConfigurationNetworkValueError.invalidPrefix
    }
    return prefix
}
