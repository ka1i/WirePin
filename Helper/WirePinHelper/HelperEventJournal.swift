import Darwin
import Foundation
import WirePinCore

struct HelperEventJournal: Sendable {
    let path: String
    var owner: uid_t = 0
    static let capacity = 500

    func read() throws -> [LogEntry] {
        let directory = try directory()
        let lock = try HelperOperationLock(directory: directory, exclusive: true, waitForAvailability: true)
        defer { withExtendedLifetime(lock) {} }
        return try read(in: directory)
    }
    func clear() throws {
        let directory = try directory()
        let lock = try HelperOperationLock(directory: directory, exclusive: true, waitForAvailability: true)
        defer { withExtendedLifetime(lock) {} }
        try write([], in: directory)
    }
    func record(_ event: LogEvent, source: LogSource = .helper, interface: InterfaceName? = nil,
                diagnostic: CommandDiagnostic? = nil, action: LogAction? = nil) {
        do {
            let directory = try directory()
            let lock = try HelperOperationLock(directory: directory, exclusive: true, waitForAvailability: true)
            defer { withExtendedLifetime(lock) {} }
            let entries = Array((try read(in: directory)).suffix(Self.capacity - 1)) + [LogEntry(source: source, event: event, interface: interface, diagnostic: diagnostic, action: action)]
            try write(entries, in: directory)
        } catch { /* Logging cannot determine whether a network operation succeeds. */ }
    }
    func handle(_ data: Data) throws -> Data {
        let request = try LogCodec.decode(LogRequest.self, from: data)
        guard request.version == .current else { throw HelperProtocolError.unsupportedVersion }
        try request.deadline.validate(at: ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(), continuousNanoseconds: SystemContinuousClock.continuousNanoseconds()))
        if request.operation == .clear { try clear() }
        return try LogCodec.encode(LogReply(requestID: request.requestID, entries: read()))
    }
    private func directory() throws -> OwnedDirectory {
        try OwnedDirectory(fd: open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), owner: owner, restricted: true)
    }
    private func read(in directory: OwnedDirectory) throws -> [LogEntry] {
        guard try directory.exists("activity.json") else { return [] }
        let entries = try JSONDecoder().decode([LogEntry].self, from: directory.read("activity.json", maximumBytes: 262_144, mode: 0o600))
        guard entries.count <= Self.capacity else { throw HelperProtocolError.messageTooLarge }
        return entries
    }
    private func write(_ entries: [LogEntry], in directory: OwnedDirectory) throws {
        if try directory.exists("activity.json") { try directory.validateFile("activity.json", mode: 0o600) }
        var retained = entries
        var data = try JSONEncoder().encode(retained)
        while data.count > 262_144, !retained.isEmpty {
            retained.removeFirst(max(1, retained.count / 10))
            data = try JSONEncoder().encode(retained)
        }
        let temporary = try directory.write(".activity-" + UUID().uuidString, data: data, mode: 0o600)
        defer { _ = temporary.remove() }
        guard renameat(directory.fd, temporary.name, directory.fd, "activity.json") == 0, fsync(directory.fd) == 0 else { throw FileSystemError.failed }
    }
}
