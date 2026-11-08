import Foundation

public enum InterfaceNameError: Error, Equatable { case invalid }

public struct InterfaceName: Codable, Hashable, Sendable {
    public let value: String

    public init(_ value: String) throws {
        let bytes = Array(value.utf8)
        func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
        guard (1...15).contains(bytes.count), let first = bytes.first, letter(first),
              bytes.allSatisfy({ letter($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw InterfaceNameError.invalid
        }
        let lower = value.lowercased()
        let prefixes = ["utun", "bridge", "awdl", "llw", "gif", "stf", "feth", "anpi", "ipsec", "vlan", "bond"]
        func numbered(_ prefix: String) -> Bool {
            lower.hasPrefix(prefix) && !lower.dropFirst(prefix.count).isEmpty && lower.dropFirst(prefix.count).allSatisfy(\.isNumber)
        }
        guard !prefixes.contains(where: lower.hasPrefix), lower != "lo", !numbered("lo"), !numbered("en") else {
            throw InterfaceNameError.invalid
        }
        self.value = value
    }

    public init(from decoder: any Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
