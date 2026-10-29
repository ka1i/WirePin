import Darwin
import Foundation
import Testing
@testable import WirePin

@Suite(.serialized)
struct SingleInstanceLockTests {
    @Test func aSecondProcessCannotAcquireAHeldLock() throws {
        let fixture = try LockFixture()
        defer { fixture.remove() }
        let owner = SingleInstanceLock(url: fixture.file)
        try #require(try owner.acquire())
        #expect(try owner.acquire())
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-MFcntl=:flock", "-MErrno=EWOULDBLOCK", "-e", """
        open(my $file, '+<', $ARGV[0]) or die $!;
        flock($file, LOCK_EX | LOCK_NB) or exit($! == EWOULDBLOCK ? 35 : 1);
        """, fixture.file.path]
        try withExtendedLifetime(owner) {
            try child.run()
            child.waitUntilExit()
            #expect(child.terminationStatus == 35)
        }
    }

    @Test func ownerExitAllowsAcquisitionWithoutReplacingTheFile() throws {
        let fixture = try LockFixture()
        defer { fixture.remove() }
        try Data().write(to: fixture.file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.file.path)
        let inode = try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.systemFileNumber] as? NSNumber
        let input = Pipe()
        let output = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-MFcntl=:flock", "-e", """
        open(my $file, '+<', $ARGV[0]) or die $!;
        flock($file, LOCK_EX | LOCK_NB) or die $!;
        $| = 1; print "ready\\n"; <STDIN>;
        """, fixture.file.path]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        try #require(output.fileHandleForReading.readData(ofLength: 6) == Data("ready\n".utf8))
        let candidate = SingleInstanceLock(url: fixture.file)
        #expect(try candidate.acquire() == false)
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        try #require(child.terminationStatus == 0)
        #expect(try candidate.acquire())
        let retainedInode = try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.systemFileNumber] as? NSNumber
        #expect(retainedInode == inode)
    }

    @Test func releasingAnOwnerLeavesTheSameLockFileAvailable() throws {
        let fixture = try LockFixture()
        defer { fixture.remove() }
        var owner: SingleInstanceLock? = SingleInstanceLock(url: fixture.file)
        try #require(try owner!.acquire())
        let inode = try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.systemFileNumber] as? NSNumber
        owner = nil
        let nextOwner = SingleInstanceLock(url: fixture.file)
        #expect(try nextOwner.acquire())
        let retainedInode = try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.systemFileNumber] as? NSNumber
        #expect(retainedInode == inode)
    }

    @Test(arguments: ["symlink", "hardlink", "fifo", "public-file", "directory"])
    func unsafeExistingFilesAreErrorsRatherThanContention(kind: String) throws {
        let fixture = try LockFixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("target")
        try Data("unchanged".utf8).write(to: target)
        switch kind {
        case "symlink": try FileManager.default.createSymbolicLink(at: fixture.file, withDestinationURL: target)
        case "hardlink": try FileManager.default.linkItem(at: target, to: fixture.file)
        case "fifo": try #require(mkfifo(fixture.file.path, 0o600) == 0)
        case "public-file":
            try Data().write(to: fixture.file)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.file.path)
        default: try FileManager.default.createDirectory(at: fixture.file, withIntermediateDirectories: false)
        }
        #expect(throws: (any Error).self) { try SingleInstanceLock(url: fixture.file).acquire() }
        #expect(try Data(contentsOf: target) == Data("unchanged".utf8))
    }

    @Test(arguments: [false, true])
    func unsafeParentDirectoriesAreRejected(symbolicLink: Bool) throws {
        let fixture = try LockFixture()
        defer { fixture.remove() }
        let parent = fixture.directory.appendingPathComponent("parent")
        if symbolicLink {
            try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: fixture.directory)
        } else {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        }
        #expect(throws: (any Error).self) {
            try SingleInstanceLock(url: parent.appendingPathComponent("instance.lock")).acquire()
        }
        #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("instance.lock").path))
    }
}

private struct LockFixture {
    let directory: URL
    var file: URL { directory.appendingPathComponent("instance.lock") }
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("WirePin.LockTests.\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}
