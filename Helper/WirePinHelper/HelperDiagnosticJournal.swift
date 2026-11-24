import Darwin
import Foundation
import WirePinCore

/// A bounded event summary, intentionally incapable of storing command output or configuration data.
enum HelperDiagnosticJournal {
    static func read(in directory: OwnedDirectory) throws -> [HelperDiagnosticEvent] {
        guard try directory.exists("events.json") else { return [] }
        let events = try JSONDecoder().decode([HelperDiagnosticEvent].self, from: directory.read("events.json", maximumBytes: 4096))
        guard events.count <= 32 else { throw FileSystemError.unsafe }
        return events
    }

    static func append(_ event: HelperDiagnosticEvent, in directory: OwnedDirectory) throws {
        let lock = try HelperOperationLock(directory: directory, exclusive: true, waitForAvailability: true)
        defer { withExtendedLifetime(lock) {} }
        let events = Array(((try? read(in: directory)) ?? []).suffix(31)) + [event]
        let temporary = try directory.write(".events-" + UUID().uuidString, data: JSONEncoder().encode(events), mode: 0o600)
        defer { _ = temporary.remove() }
        guard renameat(directory.fd, temporary.name, directory.fd, "events.json") == 0, fsync(directory.fd) == 0 else { throw FileSystemError.failed }
    }

    static func record(_ event: HelperDiagnosticEvent, installation: HelperInstallation) {
        // Diagnostics must never determine whether a service operation succeeds.
        do {
            let root = try OwnedDirectory(fd: open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC), owner: 0)
            let directory = try root.child("Library").child("Application Support").child((installation.bindingDirectoryPath as NSString).lastPathComponent)
            try directory.verify(restricted: true)
            try append(event, in: directory)
        } catch { }
    }
}
