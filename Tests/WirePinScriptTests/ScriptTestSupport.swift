import Darwin
import Foundation
import Testing
import WirePinCore

enum ScriptTestPaths {
    static let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let release = project.appending(path: "build/release")
    static let releaseEnabled = ProcessInfo.processInfo.environment["WIREPIN_TEST_RELEASE"] == "1"
    static let mountedDMGEnabled = ProcessInfo.processInfo.environment["WIREPIN_TEST_DMG"] == "1"
}

struct ScriptWorkspace {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "wirepin-script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func remove() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func contains(_ path: String) -> Bool {
        let root = directory.resolvingSymlinksInPath().path
        let candidate = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return candidate.hasPrefix(root + "/")
    }

    func write(_ text: String, to path: String) throws -> URL {
        let file = directory.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func prepareRelease() throws {
        try #require(FileManager.default.fileExists(atPath: ScriptTestPaths.release.appending(path: "WirePin.app").path),
                     "Run scripts/build-release.sh before enabling Release tests.")
        try FileManager.default.copyItem(at: ScriptTestPaths.project.appending(path: "scripts"),
                                         to: directory.appending(path: "scripts"))
        _ = try ScriptCommand.checked("/usr/bin/ditto", [ScriptTestPaths.release.path,
                                                        directory.appending(path: "build/release").path])
        _ = try write("keep this output", to: "build/dist/existing-output")
    }
}

enum ScriptCommand {
    private static let terminationGrace: TimeInterval = 0.25
    private static let killGrace: TimeInterval = 2

    static func run(_ executable: String, _ arguments: [String], directory: URL? = nil,
                    environment: [String: String] = [:], timeout: TimeInterval = 90,
                    using process: Process = Process(),
                    shouldCancel: () -> Bool = { false }) throws -> CommandRunner.Result {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, replacement in replacement }
        let result: CommandRunner.Result
        do {
            result = try CommandRunner.run(process, outputLimit: 4 * 1_024 * 1_024, timeout: timeout,
                                           terminationGracePeriod: terminationGrace, mergeStandardError: true,
                                           shouldCancel: shouldCancel)
        } catch {
            try stop(process)
            throw error
        }
        // A test command owns all descendants, including ones left by an exited leader.
        // The application runner intentionally allows background services to survive.
        try stop(process)
        return result
    }

    static func stop(_ process: Process) throws {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        try #require(pid != getpgrp(), "Refusing to signal the test runner's process group.")
        func isRunning() throws -> Bool {
            if kill(-pid, 0) == 0 { return true }
            guard errno == ESRCH else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return false
        }
        for (terminationSignal, grace) in [(SIGTERM, terminationGrace), (SIGKILL, killGrace)] {
            guard try isRunning() else { return }
            if kill(-pid, terminationSignal) != 0 && errno != ESRCH {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let deadline = ProcessInfo.processInfo.systemUptime + grace
            while try isRunning(), ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        let stillRunning = try isRunning()
        try #require(!stillRunning, "Test process group \(pid) did not stop; preserve its temporary files.")
    }

    @discardableResult
    static func checked(_ executable: String, _ arguments: [String], directory: URL? = nil) throws -> String {
        let result = try run(executable, arguments, directory: directory)
        let text = String(decoding: result.output, as: UTF8.self)
        try #require(!result.timedOut && !result.cancelled && result.status == 0, "\(text)")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
