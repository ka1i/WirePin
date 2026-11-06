import Darwin
import Foundation

func bindingJSON(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
    var object: [String: Any] = [
        "schemaVersion": 1, "bindingID": "256F6AD7-6A87-496B-81FD-E44DE912D64B", "managedUID": 501,
        "revision": String(repeating: "a", count: 40),
        "app": ["signingIdentifier": "com.ixayda.WirePin", "cdhash": String(repeating: "b", count: 40)],
        "helper": ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": String(repeating: "c", count: 40)]
    ]
    change(&object)
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

final class BindingFixture {
    let root: URL
    let directory: URL
    let file: URL
    let rootFD: Int32

    init(data: Data? = nil) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        directory = root.appendingPathComponent("WirePin")
        file = directory.appendingPathComponent("identity.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard chmod(root.path, 0o700) == 0, chmod(directory.path, 0o700) == 0 else { throw POSIXError(.EACCES) }
        rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw POSIXError(.EIO) }
        try (data ?? bindingJSON()).write(to: file)
        guard chmod(file.path, 0o600) == 0 else { throw POSIXError(.EACCES) }
    }

    deinit {
        close(rootFD)
        try? FileManager.default.removeItem(at: root)
    }
}

final class ReadAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
