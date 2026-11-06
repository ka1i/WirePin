import Darwin
import Foundation
import XCTest
import WirePinCore
@testable import WirePinHelper

final class ProtectedBindingStoreTests: XCTestCase {
    func testSelectedNamespaceMustMatchProtectedBinding() throws {
        let fixture = try BindingFixture(data: bindingJSON { $0["app"] = ["signingIdentifier": "com.ixayda.WirePin.test", "cdhash": String(repeating: "b", count: 40)] })
        let source = fixture.directory
        let destination = fixture.root.appendingPathComponent("WirePin.test")
        try FileManager.default.moveItem(at: source, to: destination)
        let selected = try HelperInstallation(appIdentifier: "com.ixayda.WirePin.test")
        let store = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), installation: selected)
        XCTAssertEqual(try store.load().app.signingIdentifier, selected.appIdentifier)
        let data = try bindingJSON()
        try data.write(to: destination.appendingPathComponent("identity.json"))
        XCTAssertEqual(chmod(destination.appendingPathComponent("identity.json").path, 0o600), 0)
        XCTAssertThrowsError(try store.load())
    }
    func testLoadsCompleteBindingAndIgnoresUnrelatedExtensions() throws {
        let fixture = try BindingFixture(data: bindingJSON { $0["future"] = true })
        let binding = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load()
        XCTAssertEqual(binding.managedUID, 501)
        XCTAssertEqual(binding.bindingID, UUID(uuidString: "256F6AD7-6A87-496B-81FD-E44DE912D64B"))
        XCTAssertEqual(binding.revision, String(repeating: "a", count: 40))
    }

    func testMissingSecurityFieldsAreRejected() throws {
        for key in ["schemaVersion", "bindingID", "managedUID", "revision", "app", "helper"] {
            let fixture = try BindingFixture(data: bindingJSON { $0.removeValue(forKey: key) })
            XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load(), key)
        }
        for role in ["app", "helper"] {
            for field in ["signingIdentifier", "cdhash"] {
                let fixture = try BindingFixture(data: bindingJSON {
                    var identity = $0[role] as! [String: Any]
                    identity.removeValue(forKey: field)
                    $0[role] = identity
                })
                XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
            }
        }
    }

    func testRejectsMalformedUIDsVersionsAndIdentities() throws {
        let changes: [(inout [String: Any]) -> Void] = [
            { $0["managedUID"] = 0 }, { $0["managedUID"] = -1 },
            { $0["managedUID"] = UInt64(UInt32.max) }, { $0["managedUID"] = UInt64(UInt32.max) + 1 },
            { $0["schemaVersion"] = 2 }, { $0["bindingID"] = "invalid" }, { $0["revision"] = "short" },
            { $0["app"] = ["signingIdentifier": "com.ixayda.wirepin", "cdhash": String(repeating: "b", count: 40)] },
            { $0["helper"] = ["signingIdentifier": "com.ixayda.WirePin.Helper", "cdhash": String(repeating: "c", count: 40)] },
            { $0["app"] = ["signingIdentifier": "com.ixayda.WirePin", "cdhash": "\" or true"] },
            { $0["helper"] = ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": String(repeating: "z", count: 40)] }
        ]
        for change in changes {
            let fixture = try BindingFixture(data: bindingJSON(change))
            XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        }
    }

    func testIdentityValidationPreservesBindingErrorsAndProductRoles() throws {
        let identities = [
            ("app", "com.example.other"),
            ("app", "com.ixayda.WirePin.helper"),
            ("helper", "com.ixayda.WirePin")
        ]
        for (role, identifier) in identities {
            let data = try bindingJSON {
                $0[role] = ["signingIdentifier": identifier, "cdhash": String(repeating: "a", count: 40)]
            }
            XCTAssertThrowsError(try HelperTrustBinding.decode(from: data)) { error in
                guard case HelperTrustError.invalidBinding = error else {
                    return XCTFail("Expected the helper binding error, received \(type(of: error))")
                }
            }
        }
    }

    func testRejectsMissingMalformedAndOversizeFiles() throws {
        for data in [Data(), Data("{".utf8), Data(repeating: 32, count: 16_385)] {
            let fixture = try BindingFixture(data: data)
            XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        }
        let fixture = try BindingFixture()
        try FileManager.default.removeItem(at: fixture.file)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
    }

    func testAcceptsExactly16KiB() throws {
        var data = try bindingJSON()
        data.append(Data(repeating: 32, count: 16_384 - data.count))
        let fixture = try BindingFixture(data: data)
        XCTAssertNoThrow(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
    }

    func testRejectsWrongOwnerAndPermissions() throws {
        let fixture = try BindingFixture()
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid() + 1).load())
        for mode: mode_t in [0o644, 0o660, 0o400, 0o1600] {
            XCTAssertEqual(chmod(fixture.file.path, mode), 0)
            XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        }
        XCTAssertEqual(chmod(fixture.file.path, 0o600), 0)
        XCTAssertEqual(chmod(fixture.directory.path, 0o750), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        XCTAssertEqual(chmod(fixture.directory.path, 0o700), 0)
        XCTAssertEqual(chmod(fixture.root.path, 0o777), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
    }

    func testRejectsSymbolicHardLinksAndNonregularFiles() throws {
        let fixture = try BindingFixture()
        let other = fixture.root.appendingPathComponent("other")
        try FileManager.default.moveItem(at: fixture.file, to: other)
        XCTAssertEqual(symlink(other.path, fixture.file.path), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        try FileManager.default.removeItem(at: fixture.file)
        XCTAssertEqual(link(other.path, fixture.file.path), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        try FileManager.default.removeItem(at: fixture.file)
        XCTAssertEqual(mkfifo(fixture.file.path, 0o600), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        try FileManager.default.removeItem(at: fixture.file)
        try FileManager.default.createDirectory(at: fixture.file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
    }

    func testRejectsSymlinkDirectoryAndExtendedACL() throws {
        let fixture = try BindingFixture()
        let moved = fixture.root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: fixture.directory, to: moved)
        XCTAssertEqual(symlink(moved.path, fixture.directory.path), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
        try FileManager.default.removeItem(at: fixture.directory)
        try FileManager.default.moveItem(at: moved, to: fixture.directory)
        var optionalACL = acl_init(1)
        var optionalEntry: acl_entry_t?
        XCTAssertEqual(acl_create_entry(&optionalACL, &optionalEntry), 0)
        let acl = try XCTUnwrap(optionalACL)
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let entry = try XCTUnwrap(optionalEntry)
        XCTAssertEqual(acl_set_tag_type(entry, ACL_EXTENDED_ALLOW), 0)
        var qualifier = UUID(uuidString: "FFFFEEEE-DDDD-CCCC-BBBB-AAAA000001F5")!.uuid
        XCTAssertEqual(acl_set_qualifier(entry, &qualifier), 0)
        var permissions: acl_permset_t?
        XCTAssertEqual(acl_get_permset(entry, &permissions), 0)
        XCTAssertEqual(acl_add_perm(try XCTUnwrap(permissions), ACL_WRITE_DATA), 0)
        XCTAssertEqual(acl_set_file(fixture.file.path, ACL_TYPE_EXTENDED, acl), 0)
        XCTAssertThrowsError(try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load())
    }

    func testRetriesInterruptedAndShortReads() throws {
        let fixture = try BindingFixture()
        let attempt = ReadAttempt()
        let store = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { fd, buffer, count in
            if attempt.next() == 1 { errno = EINTR; return -1 }
            return Darwin.read(fd, buffer, min(7, count))
        })
        XCTAssertEqual(try store.load().managedUID, 501)
    }

    func testUnrelatedDirectoryChangesDuringReadPreserveBinding() throws {
        for changeParent in [true, false] {
            let fixture = try BindingFixture()
            let expected = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid()).load()
            let parent = changeParent ? fixture.root : fixture.directory
            let unrelatedPath = parent.appendingPathComponent("unrelated").path
            let attempt = ReadAttempt()
            let store = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { fd, buffer, count in
                if attempt.next() == 1, mkdir(unrelatedPath, 0o700) != 0 { return -1 }
                return Darwin.read(fd, buffer, count)
            })
            XCTAssertEqual(try store.load(), expected)
        }
    }

    func testRejectsParentPermissionChangesDuringRead() throws {
        let fixture = try BindingFixture()
        let rootPath = fixture.root.path
        defer { _ = chmod(rootPath, 0o700) }
        let attempt = ReadAttempt()
        let store = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { fd, buffer, count in
            if attempt.next() == 1, chmod(rootPath, 0o500) != 0 { return -1 }
            return Darwin.read(fd, buffer, count)
        })
        XCTAssertThrowsError(try store.load())
        let permissions = try FileManager.default.attributesOfItem(atPath: rootPath)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions, NSNumber(value: 0o500))
    }

    func testRejectsBindingContentModificationDuringRead() throws {
        let fixture = try BindingFixture()
        let filePath = fixture.file.path
        let originalInode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: filePath)[.systemFileNumber] as? NSNumber)
        let replacement = try bindingJSON { $0["managedUID"] = 502 }
        let attempt = ReadAttempt()
        let store = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { fd, buffer, count in
            if attempt.next() == 1 {
                let writer = open(filePath, O_WRONLY | O_CLOEXEC)
                guard writer >= 0 else { return -1 }
                defer { close(writer) }
                let written = replacement.withUnsafeBytes { Darwin.write(writer, $0.baseAddress!, $0.count) }
                guard written == replacement.count else { return -1 }
            }
            return Darwin.read(fd, buffer, count)
        })
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: fixture.file), replacement)
        let currentInode = try FileManager.default.attributesOfItem(atPath: filePath)[.systemFileNumber] as? NSNumber
        XCTAssertEqual(currentInode, originalInode)
    }

    func testRejectsPrematureEOFAndReadErrors() throws {
        let fixture = try BindingFixture()
        let eof = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { _, _, _ in 0 })
        XCTAssertThrowsError(try eof.load())
        let error = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { _, _, _ in errno = EIO; return -1 })
        XCTAssertThrowsError(try error.load())
    }

    func testRejectsFileAndDirectoryReplacementDuringRead() throws {
        for replaceDirectory in [false, true] {
            let fixture = try BindingFixture()
            let attempt = ReadAttempt()
            let filePath = fixture.file.path
            let directoryPath = fixture.directory.path
            let replacementData = try bindingJSON { $0["managedUID"] = 502 }
            let store = try ProtectedBindingStore(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), readBytes: { fd, buffer, count in
                if attempt.next() == 1 {
                    if replaceDirectory {
                        _ = rename(directoryPath, directoryPath + ".old")
                        _ = mkdir(directoryPath, 0o700)
                    } else { _ = unlink(filePath) }
                    try? replacementData.write(to: URL(fileURLWithPath: filePath))
                    _ = chmod(filePath, 0o600)
                }
                return Darwin.read(fd, buffer, count)
            })
            XCTAssertThrowsError(try store.load())
        }
    }
}
