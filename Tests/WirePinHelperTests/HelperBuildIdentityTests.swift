import Foundation
import XCTest

final class HelperBuildIdentityTests: XCTestCase {
    func testGeneratedIdentityMatchesSignedHelper() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("helper")
        let source = directory.appendingPathComponent("helper.c")
        try "int main(void) { return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        try run("/usr/bin/xcrun", ["clang", source.path, "-o", helper.path])
        try run("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--identifier", "com.ixayda.WirePin.helper", helper.path])
        let signature = try run("/usr/bin/codesign", ["-dv", "--verbose=4", helper.path])
        let line = try XCTUnwrap(signature.split(separator: "\n").first { $0.hasPrefix("CDHash=") })
        let hash = String(line.dropFirst("CDHash=".count))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let generated = directory.appendingPathComponent("Identity.swift")
        try run("/bin/bash", [root.appendingPathComponent("scripts/record-helper-identity.sh").path, helper.path, generated.path])
        let caller = directory.appendingPathComponent("main.swift")
        try "print(BuiltHelperIdentity.cdhash)\n".write(to: caller, atomically: true, encoding: .utf8)
        let executable = directory.appendingPathComponent("check-identity")
        try run("/usr/bin/xcrun", ["swiftc", generated.path, caller.path, "-o", executable.path])
        let output = try run(executable.path, [])
        XCTAssertEqual(output.trimmingCharacters(in: .whitespacesAndNewlines), hash)
    }

    @discardableResult
    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "HelperBuildIdentityTests", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: text])
        }
        return text
    }
}
