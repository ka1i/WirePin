import CryptoKit
import Darwin
import Foundation
import WirePinCore

enum WireGuardRuntimeError: Error { case missing, invalid, commandFailed }

struct WireGuardRuntime {
    let directory: URL
    let versions: WireGuardRuntimeVersions
    var wg: URL { directory.appendingPathComponent("wg") }
    var wgQuick: URL { directory.appendingPathComponent("wg-quick") }
    var bash: URL { directory.appendingPathComponent("bash") }

    func requireNoRunningInterfaces() throws {
        let interfaces = try Self.execute(wg, ["show", "interfaces"])
        guard interfaces.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TunnelFailure.busy
        }
    }

    static func load(directory: URL, owner: uid_t = 0) throws -> Self {
        let held = try OwnedDirectory(fd: open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), owner: owner)
        let manifest = try JSONDecoder().decode([String: String].self, from: held.read("manifest.json", maximumBytes: 65_536))
        guard Set(["wg", "wg-quick", "wireguard-go", "bash"]).isSubset(of: Set(manifest.keys)), manifest.count <= 128 else { throw WireGuardRuntimeError.invalid }
        for (name, digest) in manifest {
            let components = name.split(separator: "/")
            let parent: OwnedDirectory
            let file: String
            if components.count == 1, ["wg", "wg-quick", "wireguard-go", "bash"].contains(name) { parent = held; file = name }
            else if components.count == 2, components[0] == "lib", !components[1].contains("..") { parent = try held.child("lib"); file = String(components[1]) }
            else { throw WireGuardRuntimeError.invalid }
            let source = try parent.read(file, maximumBytes: 128 * 1024 * 1024)
            guard ConfigurationRevision.digest(source) == digest else { throw WireGuardRuntimeError.invalid }
        }
        func version(_ name: String) throws -> String {
            try execute(directory.appendingPathComponent(name), ["--version"])
        }
        guard let versions = RuntimeVersionParser.parse(wg: try version("wg"), go: try version("wireguard-go"), bash: try version("bash")) else { throw WireGuardRuntimeError.invalid }
        return Self(directory: directory, versions: versions)
    }

    static func execute(_ url: URL, _ arguments: [String], environment: [String: String]? = nil,
                        timeout: TimeInterval = 10, cancelled: () -> Bool = { false }, observe: (CommandRunner.Result, TimeInterval) -> Void = { _, _ in }) throws -> String {
        let process = Process()
        process.executableURL = url; process.arguments = arguments
        process.environment = environment ?? ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
        process.standardInput = FileHandle.nullDevice
        let started = ProcessInfo.processInfo.systemUptime
        let result = try CommandRunner.run(process, outputLimit: 524_288, timeout: timeout, shouldCancel: cancelled)
        observe(result, ProcessInfo.processInfo.systemUptime - started)
        if result.cancelled { throw CancellationError() }
        guard result.status == 0, !result.timedOut, !result.outputLimitExceeded else { throw WireGuardRuntimeError.commandFailed }
        return String(decoding: result.output, as: UTF8.self)
    }
}

/// Builds the local copy before publication by the existing helper transaction.
enum WireGuardRuntimeInstaller {
    static func prepare(at path: String) throws {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let manager = FileManager.default
        let prefixes = ["/opt/homebrew", "/usr/local"]
        let names = ["wg", "wg-quick", "wireguard-go", "bash"]
        guard let prefix = prefixes.first(where: { prefix in
            names.allSatisfy { manager.isExecutableFile(atPath: prefix + "/bin/" + $0) }
        }) else { throw WireGuardRuntimeError.missing }
        let lib = directory.appendingPathComponent("lib", isDirectory: true)
        try manager.createDirectory(at: lib, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func copy(_ source: URL, to destination: URL) throws {
            let resolved = source.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(prefix + "/Cellar/") else { throw WireGuardRuntimeError.invalid }
            let sourceFD = open(resolved.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard sourceFD >= 0 else { throw WireGuardRuntimeError.invalid }
            defer { close(sourceFD) }
            var info = stat()
            guard fstat(sourceFD, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o022 == 0, info.st_size <= 128 * 1024 * 1024 else { throw WireGuardRuntimeError.invalid }
            let destinationFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard destinationFD >= 0 else { throw WireGuardRuntimeError.invalid }
            defer { close(destinationFD) }
            // Copy bytes only: Homebrew ownership and ACLs must not reach the private runtime.
            guard fcopyfile(sourceFD, destinationFD, nil, copyfile_flags_t(COPYFILE_DATA)) == 0,
                  fchmod(destinationFD, 0o500) == 0, fsync(destinationFD) == 0 else { throw WireGuardRuntimeError.invalid }
        }
        for name in names { try copy(URL(fileURLWithPath: prefix + "/bin/" + name), to: directory.appendingPathComponent(name)) }
        func dependencies(_ url: URL) throws -> [String] {
            let output = try WireGuardRuntime.execute(URL(fileURLWithPath: "/usr/bin/otool"), ["-L", url.path])
            return output.split(separator: "\n").dropFirst().compactMap { $0.split(whereSeparator: \.isWhitespace).first.map(String.init) }
        }
        var queue = ["wg", "wireguard-go", "bash"].map { directory.appendingPathComponent($0) }
        var index = 0
        while index < queue.count {
            guard queue.count < 128 else { throw WireGuardRuntimeError.invalid }
            let binary = queue[index]; index += 1
            for dependency in try dependencies(binary) where dependency.hasPrefix(prefix + "/") {
                let source = URL(fileURLWithPath: dependency).resolvingSymlinksInPath()
                let target = lib.appendingPathComponent(source.lastPathComponent)
                if manager.fileExists(atPath: target.path) {
                    guard try Data(contentsOf: source) == Data(contentsOf: target) else { throw WireGuardRuntimeError.invalid }
                } else { try copy(source, to: target); queue.append(target) }
            }
        }
        for binary in queue {
            guard chmod(binary.path, 0o700) == 0 else { throw WireGuardRuntimeError.invalid }
            for dependency in try dependencies(binary) where dependency.hasPrefix(prefix + "/") {
                let name = URL(fileURLWithPath: dependency).resolvingSymlinksInPath().lastPathComponent
                let reference = binary.deletingLastPathComponent() == lib ? "@loader_path/" + name : "@executable_path/lib/" + name
                _ = try WireGuardRuntime.execute(URL(fileURLWithPath: "/usr/bin/install_name_tool"), ["-change", dependency, reference, binary.path])
            }
            if binary.deletingLastPathComponent() == lib {
                _ = try WireGuardRuntime.execute(URL(fileURLWithPath: "/usr/bin/install_name_tool"), ["-id", "@loader_path/" + binary.lastPathComponent, binary.path])
            }
            _ = try WireGuardRuntime.execute(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", binary.path])
            guard chmod(binary.path, 0o500) == 0 else { throw WireGuardRuntimeError.invalid }
        }
        var manifest: [String: String] = [:]
        for binary in queue + [directory.appendingPathComponent("wg-quick")] {
            manifest[String(binary.path.dropFirst(directory.path.count + 1))] = try ConfigurationRevision.digest(Data(contentsOf: binary))
        }
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        guard chmod(directory.appendingPathComponent("manifest.json").path, 0o600) == 0 else { throw WireGuardRuntimeError.invalid }
        _ = try WireGuardRuntime.load(directory: directory, owner: geteuid())
        _ = try WireGuardRuntime.execute(directory.appendingPathComponent("bash"), ["-n", directory.appendingPathComponent("wg-quick").path])
    }

    static func entries(in parent: OwnedDirectory, name: String) throws -> [OwnedFileSystemEntry] {
        let directory = try parent.child(name)
        var result: [OwnedFileSystemEntry] = []
        for child in try directory.entryNames(maximumCount: 8) {
            if child == "lib" {
                let lib = try directory.child(child)
                for file in try lib.entryNames(maximumCount: 128) {
                    try lib.validateFile(file)
                    result.append(try OwnedFileSystemEntry(parent: lib, name: file, directory: false))
                }
                result.append(try OwnedFileSystemEntry(parent: directory, name: child, directory: true))
            } else {
                guard ["wg", "wg-quick", "wireguard-go", "bash", "manifest.json"].contains(child) else { throw FileSystemError.unsafe }
                try directory.validateFile(child)
                result.append(try OwnedFileSystemEntry(parent: directory, name: child, directory: false))
            }
        }
        result.append(try OwnedFileSystemEntry(parent: parent, name: name, directory: true))
        return result
    }
}
