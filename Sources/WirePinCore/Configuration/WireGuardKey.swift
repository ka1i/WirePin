import CryptoKit
import Foundation

public enum WireGuardKeyError: Error, Equatable, Sendable {
    case invalidEncoding, unsetPrivateKey, derivationFailed
}

public struct WireGuardPublicKey: Hashable, Sendable {
    private let bytes: Data
    public var base64EncodedString: String { bytes.base64EncodedString() }

    public init(base64Encoded: String) throws {
        bytes = try decodedKey(base64Encoded)
    }
}

public struct WireGuardPrivateKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let bytes: Data
    public var base64EncodedString: String { bytes.base64EncodedString() }
    public var description: String { "WireGuardPrivateKey(<redacted>)" }
    public var debugDescription: String { description }

    public init(base64Encoded: String) throws {
        bytes = try decodedKey(base64Encoded)
        // WireGuard treats an all-zero private key as an unset identity.
        guard bytes.contains(where: { $0 != 0 }) else { throw WireGuardKeyError.unsetPrivateKey }
    }

    public func publicKey() throws -> WireGuardPublicKey {
        do {
            let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes)
            return try WireGuardPublicKey(base64Encoded: key.publicKey.rawRepresentation.base64EncodedString())
        } catch {
            throw WireGuardKeyError.derivationFailed
        }
    }
}

public struct WireGuardPresharedKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let bytes: Data
    public var base64EncodedString: String { bytes.base64EncodedString() }
    public var description: String { "WireGuardPresharedKey(<redacted>)" }
    public var debugDescription: String { description }

    public init(base64Encoded: String) throws {
        bytes = try decodedKey(base64Encoded)
    }
}

private func decodedKey(_ text: String) throws -> Data {
    guard text.utf8.count == 44, let bytes = Data(base64Encoded: text), bytes.count == 32,
          bytes.base64EncodedString() == text else {
        throw WireGuardKeyError.invalidEncoding
    }
    return bytes
}
