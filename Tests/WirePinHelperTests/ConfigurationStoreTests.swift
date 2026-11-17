import Darwin
import Foundation
import Testing
@testable import WirePinHelper
import WirePinCore

struct ConfigurationStoreTests {
    @Test func unsetPrivateKeyIsRejectedBeforePublication() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let unsetKey = Data(repeating: 0, count: 32).base64EncodedString()
        let source = Data("[Interface]\nPrivateKey = \(unsetKey)\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        #expect(throws: ConfigurationFailureCode.invalidConfiguration) {
            try fixture.store().importConfiguration(source, name: InterfaceName("wg0"))
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
        #expect(try fixture.store().list().configurations.isEmpty)
    }

    @Test(arguments: ["", "   ", "Office/Hub", String(repeating: "x", count: 81)])
    func orphanRecordWithInvalidDisplayNameIsPreserved(_ displayName: String) throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let metadata = records.appendingPathComponent("wg0.json")
        let bytes = try JSONSerialization.data(withJSONObject: ["name": displayName, "configurationFile": "wg0.conf"])
        try bytes.write(to: metadata)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadata.path)
        #expect(throws: ConfigurationFailureCode.storageUnavailable) {
            try fixture.store().importConfiguration(fixture.source, name: InterfaceName("wg0"))
        }
        #expect(try Data(contentsOf: metadata) == bytes)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
    }

    @Test func orphanRecordForAnotherFileIsPreserved() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let metadata = records.appendingPathComponent("wg0.json")
        let bytes = Data("{\"name\":\"Office\",\"configurationFile\":\"wg1.conf\"}".utf8)
        try bytes.write(to: metadata)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadata.path)
        #expect(throws: ConfigurationFailureCode.storageUnavailable) {
            try fixture.store().importConfiguration(fixture.source, name: InterfaceName("wg0"))
        }
        #expect(try Data(contentsOf: metadata) == bytes)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
    }

    @Test func runtimeNamesDoNotRequireParseableConfiguration() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        _ = try fixture.store().importConfiguration(fixture.source, name: InterfaceName("wg0"))
        try Data("malformed configuration".utf8).write(to: fixture.file("wg1.conf"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.file("wg1.conf").path)
        #expect(try fixture.store().interfaceNames().map(\.value).sorted() == ["wg0", "wg1"])
    }

    @Test func duplicateDisplayNameIsRejected() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store()
        _ = try store.importConfiguration(fixture.source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("Office"))
        #expect(throws: ConfigurationFailureCode.displayNameConflict) {
            try store.importConfiguration(fixture.source, name: InterfaceName("wg1"), displayName: ConfigurationDisplayName("office"))
        }
    }

    @Test func maintenanceCanReadWhileHoldingTheOuterReservation() throws {
        let fixture = try ConfigurationStoreFixture()
        defer { fixture.clean() }
        let toolsURL = fixture.root.appendingPathComponent("Library/PrivilegedHelperTools")
        try FileManager.default.createDirectory(at: toolsURL, withIntermediateDirectories: false)
        let tools = try OwnedDirectory(fd: open(toolsURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC), owner: getuid())
        let reservation = try HelperOperationLock(directory: tools, exclusive: true)
        defer { withExtendedLifetime(reservation) {} }
        #expect(throws: ConfigurationFailureCode.storageUnavailable) { try fixture.store().list() }
        let store = ConfigurationStore(rootDirectoryFD: fixture.fd, expectedOwner: getuid(), lockOperations: false)
        #expect(try store.list().configurations.isEmpty)
    }

    @Test(arguments: ["private/etc", "Library/Application Support/WirePin"])
    func failedNewDirectoryPublicationLeavesNoConfiguration(parent: String) throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        var parentInfo = stat()
        try #require(stat(fixture.root.appendingPathComponent(parent).path, &parentInfo) == 0)
        let device = parentInfo.st_dev, inode = parentInfo.st_ino
        let store = fixture.store { fd in
            guard let info = try? OwnedDirectory.metadata(fd),
                  info.st_dev != device || info.st_ino != inode else { return false }
            return fsync(fd) == 0
        }
        #expect(throws: ConfigurationFailureCode.storageUnavailable) {
            try store.importConfiguration(fixture.source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("办公室"))
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("Library/Application Support/WirePin/records").path))
    }

    @Test func revocationAfterNamePublicationRollsBackBothFiles() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        var checks = 0
        #expect(throws: ConfigurationFailureCode.unauthorized) {
            try fixture.store().importConfiguration(fixture.source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("办公室")) {
                checks += 1
                if checks == 3 { throw ConfigurationFailureCode.unauthorized }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        #expect(!FileManager.default.fileExists(atPath: records.appendingPathComponent("wg0.json").path))
    }

    @Test func occupiedMetadataLeavesBothTheOldRecordAndConfigurationUntouched() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let old = Data("existing record".utf8)
        let metadata = records.appendingPathComponent("wg0.json")
        try old.write(to: metadata)
        #expect(throws: ConfigurationFailureCode.storageUnavailable) {
            try fixture.store().importConfiguration(fixture.source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("办公室"))
        }
        #expect(try Data(contentsOf: metadata) == old)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: records.path) == ["wg0.json"])
    }

    @Test func readsDisplayNamesFromBaselineRecords() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fixture.source.write(to: fixture.file("hk01.conf"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.file("hk01.conf").path)
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let metadata = Data("{\"id\":\"50BF40A4-27DF-4B1F-9D34-E44872536ABD\",\"name\":\"香港节点\",\"configurationFile\":\"hk01.conf\"}".utf8)
        try metadata.write(to: records.appendingPathComponent("hk01.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: records.appendingPathComponent("hk01.json").path)
        let result = try fixture.store().list()
        #expect(result.configurations.first?.displayName.value == "香港节点")
        #expect(result.unavailableCount == 0)
    }

    @Test(arguments: [0o600, 0o640, 0o644])
    func existingOwnerControlledConfigurationsRemainReadable(mode: Int) throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fixture.source.write(to: fixture.file("existing.conf"))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.file("existing.conf").path)
        let result = try fixture.store().list()
        #expect(result.configurations.map(\.interfaceName.value) == ["existing"])
        #expect(result.configurations.first?.displayName.value == "existing")
        #expect(result.unavailableCount == 0)
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.file("existing.conf").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == mode)
    }

    @Test(arguments: [0o620, 0o602, 0o666])
    func configurationsWritableByOthersRemainUnavailable(mode: Int) throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fixture.source.write(to: fixture.file("unsafe.conf"))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.file("unsafe.conf").path)
        let result = try fixture.store().list()
        #expect(result.configurations.isEmpty)
        #expect(result.unavailableCount == 1)
    }

    @Test func importPersistsExactSourceAndReloadsPublicSummary() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store()
        #expect(try store.list().configurations.isEmpty)
        let record = try store.importConfiguration(fixture.source, name: InterfaceName("wg0"))
        #expect(try Data(contentsOf: fixture.file("wg0.conf")) == fixture.source)
        #expect(try fixture.store().list().configurations == [record])
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.file("wg0.conf").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func namesConflictWithoutOverwritingRegardlessOfCase() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        _ = try fixture.store().importConfiguration(fixture.source, name: InterfaceName("Office"))
        #expect(throws: ConfigurationFailureCode.nameConflict) {
            try fixture.store().importConfiguration(fixture.source, name: InterfaceName("office"))
        }
        #expect(try Data(contentsOf: fixture.file("Office.conf")) == fixture.source)
    }

    @Test func invalidConfigurationAndRevokedRequestLeaveNoPartialFile() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        #expect(throws: ConfigurationFailureCode.invalidConfiguration) {
            try fixture.store().importConfiguration(Data("bad".utf8), name: InterfaceName("wg0"))
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
        var calls = 0
        #expect(throws: ConfigurationFailureCode.deadlineExpired) {
            try fixture.store().importConfiguration(fixture.source, name: InterfaceName("wg0")) {
                calls += 1
                if calls == 2 { throw ConfigurationFailureCode.deadlineExpired }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
        if FileManager.default.fileExists(atPath: fixture.directory.path) {
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
        }
    }

    @Test func failedDirectorySyncReportsUnconfirmedAndPreservesPublishedFile() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var directoryInfo = stat()
        try #require(stat(fixture.directory.path, &directoryInfo) == 0)
        let device = directoryInfo.st_dev, inode = directoryInfo.st_ino
        #expect(throws: ConfigurationFailureCode.unconfirmed) {
            try fixture.store(sync: { fd in
                guard let info = try? OwnedDirectory.metadata(fd),
                      info.st_dev != device || info.st_ino != inode else { return false }
                return fsync(fd) == 0
            }).importConfiguration(fixture.source, name: InterfaceName("wg0"))
        }
        #expect(try fixture.store().list().configurations.count == 1)
    }

    @Test func unsafeFilesAreNotReadAndSymlinkCannotBeOverwritten() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        _ = try fixture.store().importConfiguration(fixture.source, name: InterfaceName("good"))
        let secret = fixture.root.appendingPathComponent("secret")
        try fixture.source.write(to: secret)
        try FileManager.default.createSymbolicLink(at: fixture.file("bad.conf"), withDestinationURL: secret)
        #expect(throws: ConfigurationFailureCode.nameConflict) { try fixture.store().importConfiguration(fixture.source, name: InterfaceName("bad")) }
        let list = try fixture.store().list()
        #expect(list.configurations.count == 1)
        #expect(list.unavailableCount == 1)
    }
}

final class ConfigurationStoreFixture: Sendable {
    let root: URL
    let fd: Int32
    var directory: URL { root.appendingPathComponent("private/etc/wireguard") }
    let source = Data("""
    # Preserve the original text
    [Interface]
    PrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=
    Address = 10.0.0.2/24
    [Peer]
    PublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=
    AllowedIPs = 0.0.0.0/0
    """.utf8)
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WirePin-ConfigStore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("private/etc"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Library/Application Support/WirePin"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    }
    func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
    func store(sync: @escaping @Sendable (Int32) -> Bool = { fsync($0) == 0 }) -> ConfigurationStore {
        ConfigurationStore(rootDirectoryFD: fd, expectedOwner: getuid(), synchronizeDirectory: sync)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    deinit { clean(); close(fd) }
}
