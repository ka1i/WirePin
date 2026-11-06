import Foundation
import Testing
@testable import WirePin

@Suite(.timeLimit(.minutes(1)))
struct HomebrewWireGuardToolsTests {
    @Test func findsCellarFilesWithoutExecutingThem() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        try fixture.install()

        let observation = await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix])

        #expect(observation.summary == .detected(prefix: fixture.prefix.path, toolsVersion: "1.0.20210914"))
        #expect(observation.files.map(\.name) == ["wg", "wg-quick", "wireguard-go", "bash"])
        #expect(observation.files.map(\.status) == [.found(version: "1.0.20210914"), .found(version: "1.0.20210914"),
                                                  .found(version: "0.0.20250522"), .found(version: "5.3")])
        #expect(observation.files.allSatisfy { $0.path == fixture.prefix.appendingPathComponent("bin/\($0.name)").path })
        #expect(!FileManager.default.fileExists(atPath: fixture.executionMarker.path))
    }

    @Test func missingFilesAndPartialInstallationRemainDistinct() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        #expect(await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]).summary == .notDetected)

        try fixture.install()
        try FileManager.default.removeItem(at: fixture.prefix.appendingPathComponent("bin/wireguard-go"))
        #expect(await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]).summary ==
            .incomplete(prefix: fixture.prefix.path, unavailableTools: ["wireguard-go"]))
    }

    @Test func filesOutsideTheirHomebrewFormulaDoNotCountAsDetected() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        try fixture.install()
        let linked = fixture.prefix.appendingPathComponent("bin/wg")
        try FileManager.default.removeItem(at: linked)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: fixture.prefix.appendingPathComponent("Cellar/bash/5.3/bin/bash"))

        #expect(await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]).summary ==
            .incomplete(prefix: fixture.prefix.path, unavailableTools: ["wg"]))
    }

    @Test func bashOlderThanFourDoesNotSatisfyRuntimeRequirements() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        try fixture.install()
        let link = fixture.prefix.appendingPathComponent("bin/bash")
        let oldBash = fixture.prefix.appendingPathComponent("Cellar/bash/3.2/bin/bash")
        try FileManager.default.createDirectory(at: oldBash.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: link.resolvingSymlinksInPath(), to: oldBash)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: oldBash)

        #expect(await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]).summary ==
            .incomplete(prefix: fixture.prefix.path, unavailableTools: ["bash"]))
    }

    @Test func completeSecondPrefixWinsOverPartialFirstPrefix() async throws {
        let first = try HomebrewToolsFixture(), second = try HomebrewToolsFixture()
        defer { first.remove(); second.remove() }
        try first.install()
        try second.install()
        try FileManager.default.removeItem(at: first.prefix.appendingPathComponent("bin/bash"))

        #expect(await HomebrewWireGuardTools.inspect(prefixes: [first.prefix, second.prefix]).summary ==
            .detected(prefix: second.prefix.path, toolsVersion: "1.0.20210914"))
    }

    @Test func inaccessiblePathIsUnknownRatherThanAbsent() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        try Data().write(to: fixture.prefix.appendingPathComponent("bin"))

        #expect(await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]).summary == .unreadable)
    }

    @Test func mixedWireGuardToolsKegsAreNotACompleteInstallation() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        try fixture.install(quickVersion: "1.0.20260223")
        let result = await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix])
        #expect(result.summary == .mismatchedWireGuardTools(prefix: fixture.prefix.path))
    }

    @MainActor @Test func refreshObservesInstallationAfterInitialAbsence() async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        let model = HomebrewToolsModel { await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]) }
        await model.refresh()
        #expect(model.state == .observed(.notDetected))
        try fixture.install()
        await model.refresh()
        #expect(model.state == .observed(.detected(prefix: fixture.prefix.path, toolsVersion: "1.0.20210914")))
    }

    @Test(arguments: ["wg", "wg-quick", "wireguard-go", "bash"])
    func filesWithoutExecutablePermissionsDoNotCountAsDetected(tool: String) async throws {
        let fixture = try HomebrewToolsFixture()
        defer { fixture.remove() }
        try fixture.install()
        let file = fixture.prefix.appendingPathComponent("bin/\(tool)").resolvingSymlinksInPath()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        #expect(await HomebrewWireGuardTools.inspect(prefixes: [fixture.prefix]).summary ==
            .incomplete(prefix: fixture.prefix.path, unavailableTools: [tool]))
    }

}

private struct HomebrewToolsFixture {
    let prefix: URL
    var executionMarker: URL { prefix.appendingPathComponent("executed") }

    init() throws {
        prefix = FileManager.default.temporaryDirectory.appendingPathComponent("WirePin-Homebrew-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
    }

    func install(quickVersion: String = "1.0.20210914") throws {
        for (tool, formula, version) in [("wg", "wireguard-tools", "1.0.20210914"),
                                         ("wg-quick", "wireguard-tools", quickVersion),
                                         ("wireguard-go", "wireguard-go", "0.0.20250522"),
                                         ("bash", "bash", "5.3")] {
            let executable = prefix.appendingPathComponent("Cellar/\(formula)/\(version)/bin/\(tool)")
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n/bin/touch '\(executionMarker.path)'\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            let linked = prefix.appendingPathComponent("bin/\(tool)")
            try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: executable)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: prefix) }
}
