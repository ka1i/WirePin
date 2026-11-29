// SPDX-License-Identifier: AGPL-3.0-only
import Darwin
import Foundation

struct ArtifactFailure: Error, CustomStringConvertible {
    let description: String
}

func fail(_ message: String) throws -> Never {
    throw ArtifactFailure(description: message)
}

func inheritedLock(at path: String) throws -> Int32 {
    guard let value = getenv("WIREPIN_ARTIFACT_LOCK_FD"),
          let descriptor = Int32(String(cString: value)), descriptor >= 3 else {
        try fail("Missing artifact lock descriptor.")
    }
    var opened = stat()
    var expected = stat()
    guard fstat(descriptor, &opened) == 0, lstat(path, &expected) == 0,
          (expected.st_mode & S_IFMT) == S_IFREG,
          opened.st_dev == expected.st_dev, opened.st_ino == expected.st_ino,
          flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        try fail("Invalid artifact lock descriptor.")
    }
    return descriptor
}

func runLocked(path: String, command: [String]) throws -> Never {
    guard let executable = command.first, !executable.isEmpty else {
        try fail("Missing artifact command.")
    }
    let descriptor: Int32
    if getenv("WIREPIN_ARTIFACT_LOCK_FD") != nil {
        descriptor = try inheritedLock(at: path)
    } else {
        descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { try fail("Cannot open artifact lock: \(String(cString: strerror(errno)))") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            try fail("Another build or packaging workflow is running.")
        }
        var information = stat()
        guard fstat(descriptor, &information) == 0, (information.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            try fail("Artifact lock is not a regular file.")
        }
    }
    let flags = fcntl(descriptor, F_GETFD)
    guard flags >= 0, fcntl(descriptor, F_SETFD, flags & ~FD_CLOEXEC) == 0,
          setenv("WIREPIN_ARTIFACT_LOCK_FD", String(descriptor), 1) == 0 else {
        try fail("Cannot inherit artifact lock.")
    }
    let pointers = command.map { strdup($0) } + [nil]
    defer { pointers.forEach { free($0) } }
    pointers.withUnsafeBufferPointer {
        _ = execv(executable, UnsafeMutablePointer(mutating: $0.baseAddress!))
    }
    try fail("Cannot launch artifact command: \(String(cString: strerror(errno)))")
}

func publishDirectory(lock: String, staging: String, destination: String) throws {
    _ = try inheritedLock(at: lock)
    var source = stat()
    guard lstat(staging, &source) == 0, (source.st_mode & S_IFMT) == S_IFDIR else {
        try fail("Artifact staging directory is missing or invalid.")
    }
    var target = stat()
    let exists = lstat(destination, &target) == 0
    if exists {
        guard (target.st_mode & S_IFMT) == S_IFDIR else {
            try fail("Artifact destination must be a directory.")
        }
        // Exchange the complete artifact set; the previous set stays in staging for EXIT cleanup.
        guard renamex_np(staging, destination, UInt32(RENAME_SWAP)) == 0 else {
            try fail("Cannot atomically replace artifacts: \(String(cString: strerror(errno)))")
        }
    } else {
        guard errno == ENOENT, rename(staging, destination) == 0 else {
            try fail("Cannot publish artifacts: \(String(cString: strerror(errno)))")
        }
    }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "lock" where arguments.count >= 3:
        try runLocked(path: arguments[1], command: Array(arguments.dropFirst(2)))
    case "verify-lock" where arguments.count == 2:
        _ = try inheritedLock(at: arguments[1])
    case "publish" where arguments.count == 4:
        try publishDirectory(lock: arguments[1], staging: arguments[2], destination: arguments[3])
    default:
        try fail("Usage: artifact-tools.swift lock <file> <command> [args] | verify-lock <file> | publish <lock> <staging> <destination>")
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
