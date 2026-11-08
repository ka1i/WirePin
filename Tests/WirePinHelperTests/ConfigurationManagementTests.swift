import Darwin
import Foundation
import Testing
import WirePinCore
@testable import WirePinHelper

struct ConfigurationManagementTests {
    @Test func reimportRecoversMetadataLeftBeforeConfigurationPublication() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("audit0")
        let displayName = try ConfigurationDisplayName("Audit import")
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        let metadata = records.appendingPathComponent("audit0.json")
        var committedMetadata: Data?
        var validations = 0
        // Capture real persisted bytes at the pre-configuration commit boundary.
        // Recreate that snapshot after unwinding to model abrupt process exit
        // without terminating the test runner or executing a system helper.
        #expect(throws: ConfigurationFailureCode.unauthorized) {
            try fixture.store().importConfiguration(fixture.source, name: name, displayName: displayName) {
                validations += 1
                if validations == 3 {
                    committedMetadata = try Data(contentsOf: metadata)
                    throw ConfigurationFailureCode.unauthorized
                }
            }
        }
        let snapshot = try #require(committedMetadata)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try snapshot.write(to: metadata)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadata.path)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("audit0.conf").path))
        let list = try fixture.store().list()
        #expect(list.configurations.isEmpty)
        #expect(list.unavailableCount == 0)
        let imported = try fixture.store().importConfiguration(fixture.source, name: name, displayName: displayName)
        #expect(try fixture.store().list().configurations == [imported])
        #expect(try Data(contentsOf: fixture.file("audit0.conf")) == fixture.source)
    }

}
