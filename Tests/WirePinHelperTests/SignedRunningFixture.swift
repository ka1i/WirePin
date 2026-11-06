import Foundation
import Security
import XCTest

/// A real local process, signed ad hoc only for exercising the Security adapter.
final class SignedRunningFixture {
    let directory: URL
    let process: Process
    let input = Pipe()
    let code: SecCode
    let cdhash: String

    init(hardened: Bool = true, debug: Bool = false, variant: Int = 1) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("fixture.c")
        let executable = directory.appendingPathComponent("fixture")
        try "#include <stdio.h>\nint main(void) { puts(\"ready\"); fflush(stdout); getchar(); return \(variant); }\n".write(to: source, atomically: true, encoding: .utf8)
        try Self.run("/usr/bin/xcrun", ["clang", source.path, "-o", executable.path])
        var arguments = ["--force", "--sign", "-", "--identifier", "com.ixayda.WirePin.helper"]
        if hardened { arguments += ["--options", "runtime"] }
        if debug {
            let entitlements = directory.appendingPathComponent("entitlements.plist")
            let data = try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.get-task-allow": true], format: .xml, options: 0)
            try data.write(to: entitlements)
            arguments += ["--entitlements", entitlements.path]
        }
        try Self.run("/usr/bin/codesign", arguments + [executable.path])
        process = Process()
        process.executableURL = executable
        process.standardInput = input
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let ready = output.fileHandleForReading.availableData
        guard String(data: ready, encoding: .utf8)?.contains("ready") == true else { throw FixtureError.launch }
        var guest: SecCode?
        let attributes = [kSecGuestAttributePid: process.processIdentifier] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &guest) == errSecSuccess,
              let guest else { throw FixtureError.identity }
        code = guest
        guard SecCodeCheckValidity(guest, SecCSFlags(), nil) == errSecSuccess else { throw FixtureError.identity }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(unsafeBitCast(guest, to: SecStaticCode.self), SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let hash = dictionary[kSecCodeInfoUnique as String] as? Data else { throw FixtureError.identity }
        cdhash = hash.map { String(format: "%02x", $0) }.joined()
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: directory)
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw FixtureError.tool }
    }

    private enum FixtureError: Error { case launch, identity, tool }
}
