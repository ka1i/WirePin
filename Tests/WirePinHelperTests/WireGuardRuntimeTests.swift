import Darwin
import Foundation
import Testing
import WirePinCore
@testable import WirePinHelper

struct WireGuardRuntimeTests {
    @Test func cancelledCommandIsNotAnExecutionFailure() throws {
        #expect(throws: CancellationError.self) {
            try WireGuardRuntime.execute(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 1"], cancelled: { true })
        }
    }

    @Test(arguments: ["", "utun7", "failure"])
    func absentRecoveryRequiresConfirmedEmptyRuntime(interfaces: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let command = interfaces == "failure" ? "exit 1" : "printf '%s' '\(interfaces)'"
        let wg = root.appendingPathComponent("wg")
        try Data(("#!/bin/sh\n" + command + "\n").utf8).write(to: wg)
        #expect(chmod(wg.path, 0o500) == 0)
        let runtime = WireGuardRuntime(directory: root, versions: .init(wireGuardTools: "test", wireguardGo: "test", bash: "5"))
        if interfaces.isEmpty { try runtime.requireNoRunningInterfaces() }
        else { #expect(throws: (any Error).self) { try runtime.requireNoRunningInterfaces() } }
    }

    @Test func preparesLocalHomebrewRuntimeWithoutInstallingService() throws {
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/wg") else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        try WireGuardRuntimeInstaller.prepare(at: root.path)
        #expect(try WireGuardRuntime.load(directory: root, owner: getuid()).versions.bash.hasPrefix("5."))
    }
    @Test func validatesInstalledToolsAndRejectsChangedContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let versions = ["wg": "wireguard-tools v1.0.20250521", "wireguard-go": "wireguard-go v0.0.20250522", "bash": "GNU bash, version 5.3.0", "wg-quick": "quick"]
        var hashes: [String: String] = [:]
        for (name, version) in versions {
            let data = Data("#!/bin/sh\nprintf '%s\\n' '\(version)'\n".utf8)
            let file = root.appendingPathComponent(name)
            try data.write(to: file)
            #expect(chmod(file.path, 0o500) == 0)
            hashes[name] = ConfigurationRevision.digest(data)
        }
        try JSONEncoder().encode(hashes).write(to: root.appendingPathComponent("manifest.json"))
        let runtime = try WireGuardRuntime.load(directory: root, owner: getuid())
        #expect(runtime.versions.bash == "5.3.0")
        let file = root.appendingPathComponent("wg")
        #expect(chmod(file.path, 0o700) == 0)
        try Data("changed".utf8).write(to: file)
        #expect(throws: WireGuardRuntimeError.self) { try WireGuardRuntime.load(directory: root, owner: getuid()) }
    }

    @Test func commandCaptureIsBoundedAndTimeoutStopsTheOperation() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 123456789; sleep 10"]
        let start = Date()
        let result = try CommandRunner.run(process, outputLimit: 4, timeout: 0.05, terminationGracePeriod: 0.05)
        #expect(result.timedOut)
        #expect(result.output == Data("1234".utf8))
        #expect(result.outputLimitExceeded)
        #expect(Date().timeIntervalSince(start) < 3)
    }
}
