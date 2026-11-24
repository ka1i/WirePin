import Darwin
import Foundation
import Testing
import WirePinCore
@testable import WirePinHelper

struct HelperEventJournalTests {
    @Test func diagnosticJournalRemainsReadableAtItsByteLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 1,
            standardOutput: String(repeating: "o", count: 512), standardError: String(repeating: "e", count: 512))
        let entries = (0..<500).map { _ in LogEntry(source: .wireguard, event: .commandCompleted, diagnostic: diagnostic) }
        let file = directory.appendingPathComponent("activity.json")
        try JSONEncoder().encode(entries).write(to: file)
        #expect(chmod(file.path, 0o600) == 0)
        let journal = HelperEventJournal(path: directory.path, owner: getuid())
        // Seed a valid small journal, then exercise actual append/eviction.
        try JSONEncoder().encode(Array(entries.prefix(100))).write(to: file)
        for _ in 0..<150 { journal.record(.commandCompleted, diagnostic: diagnostic) }
        let stored = try journal.read()
        #expect(!stored.isEmpty)
        #expect(stored.count < 250)
        #expect((try Data(contentsOf: file)).count <= 262144)
        #expect(stored.last?.diagnostic == diagnostic)
    }

    @Test func concurrentReaderDoesNotDropAnEvent() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: url) }
        let directory = try OwnedDirectory(fd: open(url.path, O_RDONLY | O_DIRECTORY), owner: getuid(), restricted: true)
        var held: HelperOperationLock? = try HelperOperationLock(directory: directory, exclusive: true)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let journal = HelperEventJournal(path: url.path, owner: getuid())
        DispatchQueue.global().async {
            started.signal()
            journal.record(.connected, source: .wireguard)
            finished.signal()
        }
        #expect(started.wait(timeout: .now() + 2) == .success)
        #expect(finished.wait(timeout: .now() + 0.05) == .timedOut)
        withExtendedLifetime(held) {}
        held = nil
        #expect(finished.wait(timeout: .now() + 2) == .success)
        #expect(try journal.read().map(\.event) == [.connected])
    }

    @Test func boundsPersistsAndClearsEvents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = HelperEventJournal(path: directory.path, owner: getuid())
        let initial = (0..<500).map { _ in LogEntry(source: .wireguard, event: .connected, interface: try! InterfaceName("wg0")) }
        try JSONEncoder().encode(initial).write(to: directory.appendingPathComponent("activity.json"))
        #expect(chmod(directory.appendingPathComponent("activity.json").path, 0o600) == 0)
        journal.record(.connected, source: .wireguard, interface: try InterfaceName("wg0"))
        let entries = try journal.read()
        #expect(entries.count == 500)
        #expect(entries.allSatisfy { $0.source == .wireguard && $0.interface?.value == "wg0" })
        try journal.clear()
        #expect(try journal.read().isEmpty)
    }
}
