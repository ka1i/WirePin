import Foundation
import WirePinCore

enum HelperInstallError: Error, Equatable, Sendable {
    case busy, invalidBundle, authorizationCancelled, authorizationFailed, invalidResponse
}

/// The only elevated entry point executes a root-owned copy pinned before authorization.
/// Arguments cross both shell and AppleScript interpreters, so each is quoted separately.
enum HelperInstallBootstrap {
    static func script(helperURL: URL, request: FirstInstallRequest, stagingID: UUID = UUID()) throws -> String {
        let directory = "/private/var/tmp/com.ixayda.WirePin.install.\(stagingID.uuidString)"
        let executable = directory + "/helper"
        let requirement = try request.helper.requirementString()
        let encoded = try JSONEncoder().encode(request).base64EncodedString()
        let commands = [
            "umask 077",
            "/bin/mkdir -m 0700 \(shellQuote(directory)) || exit 1",
            "trap \(shellQuote("/bin/rm -rf " + shellQuote(directory))) EXIT",
            "/usr/bin/install -o root -g wheel -m 0500 \(shellQuote(helperURL.path)) \(shellQuote(executable)) || exit 1",
            "/usr/bin/codesign --verify --strict \(shellQuote("-R=" + requirement)) \(shellQuote(executable)) || exit 1",
            "\(shellQuote(executable)) --install \(shellQuote(encoded))"
        ].joined(separator: "\n")
        // Start with a clean environment; inherited shell/DYLD variables never reach root code.
        let command = "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " + shellQuote(commands)
        return "do shell script \(appleScriptQuote(command)) with administrator privileges"
    }

    static func decodeReceipt(_ output: String, requestID: UUID) throws -> FirstInstallReceipt {
        guard output.utf8.count <= 16_384,
              let data = output.data(using: .utf8),
              let receipt = try? JSONDecoder().decode(FirstInstallReceipt.self, from: data),
              receipt.requestID == requestID else { throw HelperInstallError.invalidResponse }
        return receipt
    }

    static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func appleScriptQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    static func authorizationFailure(number: Int?) -> HelperInstallError {
        number == -128 ? .authorizationCancelled : .authorizationFailed
    }

    /// NSAppleScript stays on the main thread so macOS attributes its prompt to WirePin.
    @MainActor static func authorize(_ source: String) throws -> String {
        guard let script = NSAppleScript(source: source) else { throw HelperInstallError.authorizationFailed }
        var details: NSDictionary?
        let reply = script.executeAndReturnError(&details)
        if let details {
            throw authorizationFailure(number: (details[NSAppleScript.errorNumber] as? NSNumber)?.intValue)
        }
        guard let output = reply.stringValue, output.utf8.count <= 16_384 else { throw HelperInstallError.invalidResponse }
        return output
    }
}
