import Foundation

public enum HelperProtocolLimits {
    public static let maximumMessageBytes = 1_048_576
    public static let maximumRequestNanoseconds: UInt64 = 30_000_000_000
    public static let responseAllowanceNanoseconds: UInt64 = 5_000_000_000
}

/// Carries only fixed wire codes; underlying decoder errors and input never escape.
public enum HelperProtocolError: String, Sendable, Error {
    case invalidRequest, unsupportedVersion, unsupportedAction, messageTooLarge
    case deadlineExpired, deadlineOutOfRange, bootSessionMismatch
}

public struct ProtocolVersion: Codable, Equatable, Sendable {
    public static let current = ProtocolVersion(supportedMinor: 2)
    public let major: UInt
    public let minor: UInt

    public init(major: UInt, minor: UInt) throws {
        guard major == 1 else { throw HelperProtocolError.unsupportedVersion }
        self.major = major
        self.minor = minor
    }

    private init(supportedMinor: UInt) {
        major = 1
        minor = supportedMinor
    }

    private enum CodingKeys: String, CodingKey { case major, minor }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let major = try container.decode(UInt.self, forKey: .major)
        let minor = container.contains(.minor) ? try container.decode(UInt.self, forKey: .minor) : 0
        try self.init(major: major, minor: minor)
    }
}

enum HelperMessageCodec {
    static func encodeMessage<T: Encodable>(_ message: T) throws -> Data {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(message)
            try checkSize(data)
            return data
        } catch let error as HelperProtocolError {
            throw error
        } catch {
            throw HelperProtocolError.invalidRequest
        }
    }

    static func decodeMessage<T: Decodable>(_ data: Data) throws -> T {
        try checkSize(data)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch let error as HelperProtocolError {
            throw error
        } catch {
            throw HelperProtocolError.invalidRequest
        }
    }

    private static func checkSize(_ data: Data) throws {
        guard data.count <= HelperProtocolLimits.maximumMessageBytes else { throw HelperProtocolError.messageTooLarge }
    }
}
