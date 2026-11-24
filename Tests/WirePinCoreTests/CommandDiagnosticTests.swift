import Foundation
import Testing
@testable import WirePinCore

struct CommandDiagnosticTests {
    @Test func truncatedOutputIsMarkedAfterPersistence() throws {
        let original = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 1,
            standardOutput: String(repeating: "中", count: 171), standardError: String(repeating: "x", count: 513))
        let diagnostic = try JSONDecoder().decode(CommandDiagnostic.self, from: JSONEncoder().encode(original))
        #expect(diagnostic.standardOutput.utf8.count <= 512)
        #expect(diagnostic.standardError.utf8.count <= 512)
        #expect(diagnostic.line.contains("  stdout | … 输出过长，后续内容已省略"))
        #expect(diagnostic.line.contains("  stderr | … 输出过长，后续内容已省略"))
        #expect(diagnostic == original)
    }

    @Test func completeOutputAtTheLimitIsNotMarkedAsTruncated() throws {
        let diagnostic = CommandDiagnostic(command: .down, outcome: .succeeded, exitStatus: 0, durationMilliseconds: 1,
            standardOutput: String(repeating: "x", count: 512))
        #expect(!diagnostic.line.contains("已省略"))
    }

    @Test func legacyDiagnosticRemainsReadableWithoutTruncationFields() throws {
        let data = Data(#"{"command":"up","outcome":"failed","exitStatus":1,"durationMilliseconds":20,"standardOutput":"","standardError":"denied"}"#.utf8)
        let diagnostic = try JSONDecoder().decode(CommandDiagnostic.self, from: data)
        #expect(diagnostic.standardError == "denied")
        #expect(!diagnostic.line.contains("已省略"))
    }

    @Test(arguments: ["endpoint.example:51820", "endpoint.example.", "gateway:51820", "gateway", "[2001:db8::1]:51820"])
    func endpointFailuresDoNotExposeTheEndpoint(endpoint: String) throws {
        let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 25,
            standardOutput: "Endpoint = \(endpoint)", standardError: "Unable to resolve endpoint: \(endpoint)")
        let entry = LogEntry(source: .wireguard, event: .commandCompleted, diagnostic: diagnostic)
        let encoded = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        #expect(!encoded.contains(endpoint))
        #expect(diagnostic.standardError.contains("Unable to resolve endpoint:"))
        #expect(diagnostic.standardError.contains("[REDACTED]"))
        #expect(try JSONDecoder().decode(LogEntry.self, from: Data(encoded.utf8)).diagnostic == diagnostic)
    }

    @Test(arguments: ["endpoint.example", "ENDPOINT.EXAMPLE", "endpoint.123", "3gateway:51820", "edge-gw.local.:51820"])
    func hostnameInResolverOutputIsRedactedWithoutLosingTheFailure(hostname: String) {
        let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 25,
            standardError: "Temporary failure in name resolution for \(hostname)")
        #expect(diagnostic.standardError == "Temporary failure in name resolution for [REDACTED]")
    }

    @Test func diagnosticPreservesFailureEvidenceWithoutSecrets() throws {
        let key = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="
        let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 2, durationMilliseconds: 125,
            standardOutput: "interface setup", standardError: "PrivateKey = \(key)\nopen /Users/example/private.conf: denied at 192.0.2.1:51820")
        let entry = LogEntry(source: .wireguard, event: .commandCompleted, interface: try InterfaceName("wg0"), diagnostic: diagnostic)
        let encoded = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        #expect(!encoded.contains(key))
        #expect(!encoded.contains("/Users/example"))
        #expect(!encoded.contains("192.0.2.1"))
        #expect(entry.line.contains("125 ms"))
        #expect(entry.line.contains("2"))
        #expect(entry.line.contains("denied"))
        #expect(try JSONDecoder().decode(LogEntry.self, from: JSONEncoder().encode(entry)).diagnostic == diagnostic)
    }
    @Test func commandOutputIsBoundedWithoutLosingItsOutcome() {
        let diagnostic = CommandDiagnostic(command: .down, outcome: .timedOut, exitStatus: 15, durationMilliseconds: 15000,
            standardOutput: String(repeating: "x", count: 5000), standardError: "timed out")
        #expect(diagnostic.standardOutput.utf8.count <= 512)
        #expect(diagnostic.outcome == .timedOut)
    }
}
