// SPDX-License-Identifier: AGPL-3.0-only
import Darwin
import Foundation

public enum CommandRunner {
    public static let defaultTerminationGracePeriod: TimeInterval = 1
    public struct Result {
        public let status: Int32
        public let output: Data
        public let errorOutput: Data
        public let outputLimitExceeded: Bool
        public let timedOut: Bool
        public let cancelled: Bool
    }

    public static func run(_ executable: URL, arguments: [String], outputLimit: Int) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let result = try run(process, outputLimit: outputLimit, mergeStandardError: true)
        return (result.status, String(decoding: result.output, as: UTF8.self))
    }

    /// Drains both streams while the child runs, even after the capture limit.
    /// Cancellation/timeout terminates the isolated foreground process group,
    /// including descendants that outlive their parent. Normal exit preserves
    /// deliberately backgrounded services such as wireguard-go.
    public static func run(
        _ process: Process,
        outputLimit: Int,
        timeout: TimeInterval? = nil,
        terminationGracePeriod: TimeInterval = Self.defaultTerminationGracePeriod,
        mergeStandardError: Bool = false,
        shouldCancel: () -> Bool = { false }
    ) throws -> Result {
        let stdout = Pipe()
        let stderr = mergeStandardError ? nil : Pipe()
        process.standardOutput = stdout
        process.standardError = stderr ?? stdout
        defer {
            for pipe in [stdout, stderr].compactMap({ $0 }) {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
        }
        let output = try Capture(stdout.fileHandleForReading, limit: outputLimit)
        let errors = try stderr.map { try Capture($0.fileHandleForReading, limit: outputLimit) }
        try process.run()
        let pid = process.processIdentifier
        // Foundation Process creates an independent group on Darwin. Never
        // signal a group shared with this Helper if that invariant changes.
        let isolatedGroup = getpgid(pid) == pid && pid != getpgrp()
        func signalOperation(_ signal: Int32) {
            if isolatedGroup { _ = kill(-pid, signal) }
            else if process.isRunning { _ = kill(pid, signal) }
        }
        func groupIsRunning() -> Bool { isolatedGroup && kill(-pid, 0) == 0 }
        let startedAt = ProcessInfo.processInfo.systemUptime
        var terminationStartedAt: TimeInterval?
        var timedOut = false
        var cancelled = false
        do {
            while true {
                try output.drain()
                try errors?.drain()
                let now = ProcessInfo.processInfo.systemUptime
                if let terminationStartedAt {
                    if now - terminationStartedAt >= max(0, terminationGracePeriod) {
                        signalOperation(SIGKILL)
                        if !process.isRunning { break }
                    } else if !process.isRunning && !groupIsRunning() {
                        break
                    }
                } else {
                    guard process.isRunning else { break }
                    cancelled = shouldCancel()
                    timedOut = timeout.map { now - startedAt >= max(0, $0) } ?? false
                    if cancelled || timedOut {
                        terminationStartedAt = now
                        signalOperation(SIGTERM)
                    }
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            // The child may have written its final bytes between drain and exit.
            try output.drain()
            try errors?.drain()
        } catch {
            signalOperation(SIGKILL)
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        return Result(
            status: process.terminationStatus,
            output: output.data,
            errorOutput: errors?.data ?? Data(),
            outputLimitExceeded: output.exceeded || (errors?.exceeded ?? false),
            timedOut: timedOut,
            cancelled: cancelled
        )
    }

    private final class Capture {
        let descriptor: Int32
        let limit: Int
        var data = Data()
        var exceeded = false

        init(_ handle: FileHandle, limit: Int) throws {
            descriptor = handle.fileDescriptor
            self.limit = max(0, limit)
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        func drain() throws {
            var buffer = [UInt8](repeating: 0, count: 8_192)
            // Bound each pass so continuously writing children cannot starve
            // cancellation, deadlines or the other output stream.
            for _ in 0..<32 {
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    let remaining = max(0, limit - data.count)
                    exceeded = exceeded || count > remaining
                    data.append(contentsOf: buffer.prefix(min(count, remaining)))
                } else if count == 0 || errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                } else if errno != EINTR {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }
}
