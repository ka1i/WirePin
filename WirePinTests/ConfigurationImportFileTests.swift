import Darwin
import Foundation
import Testing
@testable import WirePin

@Suite(.timeLimit(.minutes(1)))
struct ConfigurationImportFileTests {
    @Test func systemDirectorySelectionFollowsDirectoryLinks() throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        let link = fixture.directory.appendingPathComponent("system")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/private/etc/wireguard"))
        #expect(ConfigurationImportFile.isSystemConfiguration(link))
        #expect(!ConfigurationImportFile.isSystemConfiguration(fixture.file))
    }

    @Test(arguments: [0, 1, 262143, 262144])
    func preservesExactBytesAndFilename(count: Int) throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        let bytes = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: fixture.file)
        let result = try ConfigurationImportFile.read(fixture.file)
        #expect(result.source == bytes)
        #expect(result.suggestedName == "Mixed Case.long")
    }

    @Test(arguments: [262145, 524288])
    func rejectsOversizedFile(count: Int) throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        try Data(repeating: 65, count: count).write(to: fixture.file)
        #expect(throws: ConfigurationImportFileError.tooLarge) {
            try ConfigurationImportFile.read(fixture.file)
        }
    }

    @Test func rejectsSymbolicLink() throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        try Data([1]).write(to: fixture.file)
        let link = fixture.directory.appendingPathComponent("link.conf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.file)
        #expect(throws: ConfigurationImportFileError.notRegularFile) {
            try ConfigurationImportFile.read(link)
        }
    }

    @Test func rejectsDirectoryAndFIFOWithoutBlocking() throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        #expect(throws: ConfigurationImportFileError.notRegularFile) {
            try ConfigurationImportFile.read(fixture.directory)
        }
        #expect(mkfifo(fixture.file.path, 0o600) == 0)
        #expect(throws: ConfigurationImportFileError.notRegularFile) {
            try ConfigurationImportFile.read(fixture.file)
        }
    }

    @Test func rejectsNonFileURLAndMissingFile() throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        #expect(throws: ConfigurationImportFileError.unreadable) {
            try ConfigurationImportFile.read(URL(string: "https://invalid.example/config.conf")!)
        }
        #expect(throws: ConfigurationImportFileError.unreadable) {
            try ConfigurationImportFile.read(fixture.file)
        }
    }

    @Test func honorsCancellation() async throws {
        let fixture = try ImportFileFixture(); defer { fixture.clean() }
        try Data([1]).write(to: fixture.file)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ConfigurationImportFile.read(fixture.file)
        }
        do {
            _ = try await task.value
            Issue.record("Cancelled read returned a configuration")
        } catch {
            #expect(error is CancellationError)
        }
    }
}

private struct ImportFileFixture: Sendable {
    let directory: URL
    var file: URL { directory.appendingPathComponent("Mixed Case.long.conf") }
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("WirePinImportFile-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func clean() { try? FileManager.default.removeItem(at: directory) }
}
