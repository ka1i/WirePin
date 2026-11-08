import Foundation

public enum ConfigurationDisplayNameError: Error { case invalid }

/// A user-facing label, independent of the interface and its filename.
public struct ConfigurationDisplayName: Codable, Hashable, Sendable {
    public let value: String

    public init(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80, !trimmed.contains("/") else {
            throw ConfigurationDisplayNameError.invalid
        }
        self.value = trimmed
    }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
