import Darwin
import Foundation

enum BoundedProcess {
    enum Failure: Error { case failed }

    /// No shell and no output pipe: launchctl cannot block us by filling stdout/stderr.
    static func run(executable: String, arguments: [String], timeout: TimeInterval = 10) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if finished.wait(timeout: .now() + 0.5) != .success { _ = kill(process.processIdentifier, SIGKILL) }
            _ = finished.wait(timeout: .now() + 0.5)
            throw Failure.failed
        }
        guard process.terminationReason == .exit else { throw Failure.failed }
        return process.terminationStatus
    }
}
