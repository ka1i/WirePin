import Darwin
import Foundation
import Testing
import WirePinCore
@testable import WirePinHelper

struct TunnelEngineTests {
    @Test func restoredMappingUsesTheExistingSocketTimestamp() throws {
        let directory = URL(fileURLWithPath: "/tmp/WirePin-Mapping-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketPath = directory.appendingPathComponent("utun7.sock").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(socketPath.utf8) + [0]) }
        let socketFD = socket(AF_UNIX, SOCK_DGRAM, 0)
        defer { close(socketFD) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0)
        var times = [timespec(tv_sec: 1000, tv_nsec: 0), timespec(tv_sec: 1000, tv_nsec: 0)]
        try #require(utimensat(AT_FDCWD, socketPath, &times, AT_SYMLINK_NOFOLLOW) == 0)
        try TunnelEngine.restoreMapping(in: directory, name: "wg0", device: "utun7", owner: getuid())
        #expect(try TunnelEngine.mappedDevice(in: directory, name: "wg0", owner: getuid()) == "utun7")
        var mapping = stat()
        try #require(lstat(directory.appendingPathComponent("wg0.name").path, &mapping) == 0)
        #expect(mapping.st_mtimespec.tv_sec == 1000)
        try Data("utun8\n".utf8).write(to: directory.appendingPathComponent("wg0.name"))
        #expect(throws: TunnelFailure.unconfirmed) {
            try TunnelEngine.restoreMapping(in: directory, name: "wg0", device: "utun7", owner: getuid())
        }
    }

    @Test func mappedInterfacesTakePrecedenceOverSameKeyAlternatives() throws {
        let names = try [InterfaceName("alternate"), InterfaceName("mapped")]
        let result = try TunnelEngine.resolveDevices(names: names, live: ["utun1"],
            mapping: { $0.value == "mapped" ? "utun1" : nil }, expectedKey: { _ in "key" }, publicKey: { _ in "key" })
        #expect(result == [names[1]: "utun1"])
    }

    @Test func invalidUnusedConfigurationDoesNotInvalidateMappedInterface() throws {
        let names = try [InterfaceName("broken"), InterfaceName("mapped")]
        let result = try TunnelEngine.resolveDevices(names: names, live: ["utun1"],
            mapping: { $0.value == "mapped" ? "utun1" : nil },
            expectedKey: { if $0.value == "broken" { throw TunnelFailure.invalidRequest }; return "key" }, publicKey: { _ in "key" })
        #expect(result == [names[1]: "utun1"])
    }

    @Test func fallbackDoesNotGuessBetweenTwoConfigurationsWithTheSameKey() throws {
        let names = try [InterfaceName("first"), InterfaceName("second")]
        #expect(throws: TunnelFailure.unconfirmed) {
            try TunnelEngine.resolveDevices(names: names, live: ["utun1"], mapping: { _ in nil }, expectedKey: { _ in "key" }, publicKey: { _ in "key" })
        }
    }

    @Test func missingOrStaleMappingsRecoverOnlyAUniqueMatchingPublicKey() throws {
        let keys = ["utun1": "mine", "utun2": "another"]
        let lookup: (String) throws -> String = { keys[$0]! }
        #expect(try TunnelEngine.matchedDevice(mapped: nil, live: Set(keys.keys), expectedKey: "mine", publicKey: lookup) == "utun1")
        #expect(try TunnelEngine.matchedDevice(mapped: "utun9", live: Set(keys.keys), expectedKey: "mine", publicKey: lookup) == "utun1")
        #expect(try TunnelEngine.matchedDevice(mapped: nil, live: Set(keys.keys), expectedKey: "absent", publicKey: lookup) == nil)
        #expect(throws: TunnelFailure.unconfirmed) {
            try TunnelEngine.matchedDevice(mapped: nil, live: Set(keys.keys), expectedKey: "mine", publicKey: { _ in "mine" })
        }
        #expect(throws: TunnelFailure.unconfirmed) {
            try TunnelEngine.matchedDevice(mapped: "utun2", live: Set(keys.keys), expectedKey: "mine", publicKey: lookup)
        }
    }

    @Test func ignoresStaleMappingAfterSocketDisappears() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("utun42\n".utf8).write(to: directory.appendingPathComponent("wg0.name"))
        #expect(try TunnelEngine.mappedDevice(in: directory, name: "wg0", owner: getuid()) == nil)
    }
}
