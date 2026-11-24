import Darwin
import Foundation
import WirePinCore

enum TunnelStartFailure: Error { case cleanupIncomplete(ActiveTunnel) }

struct TunnelEngine: Sendable {
    let installation: HelperInstallation
    var lockOperations = true
    var runtimeDirectory: URL?
    private var root: URL { URL(fileURLWithPath: installation.bindingDirectoryPath, isDirectory: true) }

    func environment(store: ConfigurationStore) -> TunnelService.Environment {
        .init(load: load, save: save, source: { try store.readSource($0) }, start: start, stop: stop, running: running, discover: { try discover(store: store) }, statistics: statistics,
              executionRevision: { try ConfigurationRevision.digest(ConfigurationRuntimeSource.render($0)) },
              record: { event, name, action in HelperEventJournal(path: installation.bindingDirectoryPath).record(event, source: .wireguard, interface: name, action: action) })
    }

    /// Reconcile configuration names and surviving execution snapshots with the live runtime.
    /// A matching public key is required before adopting an interface or preparing its stop snapshot.
    func discover(store: ConfigurationStore) throws -> [ActiveTunnel] {
        let operationLock = try lock()
        defer { withExtendedLifetime(operationLock) {} }
        let directory = try directory()
        let list = try store.list()
        var names = Set(list.configurations.map(\.interfaceName) + list.unavailableConfigurations.compactMap { $0.repairReference?.interfaceName })
        let sessions = try directory.exists("sessions") ? directory.child("sessions") : nil
        if installation.appIdentifier == HelperServiceIdentity.appIdentifier, let sessions {
            for file in try sessions.entryNames(maximumCount: 512) where file.hasSuffix(".conf") {
                if let name = try? InterfaceName(String(file.dropLast(5))) { names.insert(name) }
            }
        }
        guard !names.isEmpty else { return [] }
        let runtime = try runtime()
        let live = try interfaces(runtime)
        struct Candidate {
            let publicKey: String
            let revision: String
            let executionRevision: String
        }
        var candidates: [InterfaceName: Candidate] = [:]
        func candidate(_ name: InterfaceName) throws -> Candidate {
            if let existing = candidates[name] { return existing }
            let file = runtimeName(name) + ".conf"
            let storedSource = try? store.readSource(name)
            let source: Data
            if try sessions?.exists(file) == true, let sessions {
                source = try sessions.read(file, maximumBytes: ConfigurationParser.maximumBytes, mode: 0o600)
            } else if let storedSource { source = try ConfigurationRuntimeSource.render(storedSource) }
            else { throw TunnelFailure.unconfirmed }
            let executionRevision = ConfigurationRevision.digest(source)
            let revision = storedSource.flatMap { original in
                (try? ConfigurationRuntimeSource.render(original)) == source ? ConfigurationRevision.digest(original) : nil
            } ?? executionRevision
            let value = Candidate(publicKey: try ConfigurationParser.parse(source).summary.interfacePublicKey.base64EncodedString,
                                  revision: revision, executionRevision: executionRevision)
            candidates[name] = value
            return value
        }
        let devices = try Self.resolveDevices(names: names.sorted { $0.value < $1.value }, live: live,
            mapping: { try device(for: $0) }, expectedKey: { try candidate($0).publicKey }, publicKey: {
                try WireGuardRuntime.execute(runtime.wg, ["show", $0, "public-key"]).trimmingCharacters(in: .whitespacesAndNewlines)
            })
        return try devices.sorted { $0.key.value < $1.key.value }.map { entry in
            let value = try candidate(entry.key)
            return ActiveTunnel(name: entry.key, device: entry.value, revision: value.revision, startedAt: Date(), executionRevision: value.executionRevision)
        }
    }

    /// Resolve authoritative mappings before inspecting fallback candidates. Unused broken configurations
    /// must not invalidate known interfaces, and a shared key alone cannot choose between two candidates.
    static func resolveDevices(names: [InterfaceName], live: Set<String>, mapping: (InterfaceName) throws -> String?,
                               expectedKey: (InterfaceName) throws -> String, publicKey: (String) throws -> String) throws -> [InterfaceName: String] {
        var resolved: [InterfaceName: String] = [:]
        for name in names {
            guard let device = try mapping(name), live.contains(device) else { continue }
            guard !resolved.values.contains(device), try publicKey(device) == expectedKey(name) else { throw TunnelFailure.unconfirmed }
            resolved[name] = device
        }
        let remaining = live.subtracting(resolved.values)
        guard !remaining.isEmpty else { return resolved }
        var fallback: [String: InterfaceName] = [:]
        var unreadable = false
        for name in names where resolved[name] == nil {
            let key: String
            do { key = try expectedKey(name) }
            catch { unreadable = true; continue }
            guard let device = try matchedDevice(mapped: nil, live: remaining, expectedKey: key, publicKey: publicKey) else { continue }
            guard fallback[device] == nil else { throw TunnelFailure.unconfirmed }
            fallback[device] = name
        }
        if unreadable, !remaining.subtracting(fallback.keys).isEmpty { throw TunnelFailure.unconfirmed }
        for (device, name) in fallback { resolved[name] = device }
        return resolved
    }

    /// Name files can be lost while a userspace interface is still running. Recover by identity.
    static func matchedDevice(mapped: String?, live: Set<String>, expectedKey: String,
                              publicKey: (String) throws -> String) throws -> String? {
        if let mapped, live.contains(mapped) {
            guard try publicKey(mapped) == expectedKey else { throw TunnelFailure.unconfirmed }
            return mapped
        }
        let matches = try live.filter { try publicKey($0) == expectedKey }
        guard matches.count <= 1 else { throw TunnelFailure.unconfirmed }
        return matches.first
    }

    func load() throws -> TunnelSnapshot {
        let directory = try directory()
        guard try directory.exists("tunnels.json") else { return TunnelSnapshot() }
        var value = try JSONDecoder().decode(TunnelSnapshot.self, from: directory.read("tunnels.json", maximumBytes: 131_072))
        if let active = value.active, active.device.isEmpty, let device = try device(for: active.name) {
            value.active = ActiveTunnel(name: active.name, device: device, revision: active.revision, startedAt: active.startedAt, executionRevision: active.executionRevision, lastObservedAt: active.lastObservedAt)
        }
        return value
    }

    func save(_ snapshot: TunnelSnapshot) throws {
        let directory = try directory()
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= 131_072 else { throw TunnelFailure.unavailable }
        if try directory.exists("tunnels.json") { try directory.validateFile("tunnels.json", mode: 0o600) }
        let temporary = try directory.write(".tunnels-" + UUID().uuidString, data: data, mode: 0o600)
        defer { _ = temporary.remove() }
        guard renameat(directory.fd, temporary.name, directory.fd, "tunnels.json") == 0, fsync(directory.fd) == 0 else { throw TunnelFailure.unconfirmed }
    }

    func start(_ name: InterfaceName, source: Data, cancelled: @Sendable () -> Bool) throws -> String {
        let operationLock = try lock()
        defer { withExtendedLifetime(operationLock) {} }
        let runtime = try runtime()
        let directory = try directory()
        if try !directory.exists("sessions") { _ = try directory.makeDirectory("sessions", mode: 0o700) }
        let sessions = try directory.child("sessions")
        let stem = runtimeName(name)
        let file = stem + ".conf"
        guard try device(for: name) == nil else { throw TunnelFailure.busy }
        if try sessions.exists(file) { try sessions.validateFile(file); guard unlinkat(sessions.fd, file, 0) == 0 else { throw TunnelFailure.unavailable } }
        _ = try sessions.write(file, data: ConfigurationRuntimeSource.render(source), mode: 0o600)
        let path = try OwnedDirectory.path(sessions.fd) + "/" + file
        do {
            try execute(.up, name: name, runtime: runtime, path: path, timeout: 20, cancelled: cancelled)
            guard let device = try device(for: name), try interfaces(runtime).contains(device) else { throw TunnelFailure.unconfirmed }
            return device
        } catch {
            let anchor = ActiveTunnel(name: name, device: (try? device(for: name)) ?? "", revision: ConfigurationRevision.digest(source), startedAt: Date(), executionRevision: try ConfigurationRevision.digest(ConfigurationRuntimeSource.render(source)))
            do { try stopUnlocked(anchor, runtime: runtime) }
            catch { throw TunnelStartFailure.cleanupIncomplete(anchor) }
            throw error
        }
    }

    func stop(_ active: ActiveTunnel) throws {
        let operationLock = try lock()
        defer { withExtendedLifetime(operationLock) {} }
        try stopUnlocked(active, runtime: runtime())
    }

    private func stopUnlocked(_ active: ActiveTunnel, runtime: WireGuardRuntime) throws {
        let knownDevice = active.device.isEmpty ? try device(for: active.name) : active.device
        let snapshot = root.appendingPathComponent("sessions/" + runtimeName(active.name) + ".conf")
        if let knownDevice, try interfaces(runtime).contains(knownDevice) {
            guard try running(active) else { throw TunnelFailure.unconfirmed }
            try prepareStopSnapshot(active)
            try Self.restoreMapping(in: URL(fileURLWithPath: "/var/run/wireguard"), name: runtimeName(active.name), device: knownDevice)
            var stopError: (any Error)?
            do { try execute(.down, name: active.name, runtime: runtime, path: snapshot.path, timeout: 15) }
            catch { stopError = error }
            guard try !interfaces(runtime).contains(knownDevice) else { throw stopError ?? TunnelFailure.unconfirmed }
        } else if knownDevice == nil, try device(for: active.name) != nil { throw TunnelFailure.unconfirmed }
        if try directory().exists("sessions") {
            let sessions = try directory().child("sessions")
            let file = runtimeName(active.name) + ".conf"
            if try sessions.exists(file) {
                try sessions.validateFile(file, mode: 0o600)
                guard unlinkat(sessions.fd, file, 0) == 0, fsync(sessions.fd) == 0 else { throw TunnelFailure.unconfirmed }
            }
        }
    }

    func running(_ active: ActiveTunnel) throws -> Bool {
        let runtime = try runtime()
        guard let current = try device(for: active.name) ?? (active.device.isEmpty ? nil : active.device) else { return false }
        guard try interfaces(runtime).contains(current) else { return false }
        // A utun number can be reused. Validate its public key before treating it as ours.
        let source = try sessionSource(active.name)
        guard ConfigurationRevision.digest(source) == (active.executionRevision ?? active.revision) else { throw TunnelFailure.unconfirmed }
        let expected = try ConfigurationParser.parse(source).summary.interfacePublicKey.base64EncodedString
        let actual = try WireGuardRuntime.execute(runtime.wg, ["show", current, "public-key"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard expected == actual else { throw TunnelFailure.unconfirmed }
        return true
    }

    func statistics(_ active: ActiveTunnel) throws -> TunnelStatistics? {
        guard try running(active), let device = try device(for: active.name) ?? (active.device.isEmpty ? nil : active.device) else { return nil }
        let output = try WireGuardRuntime.execute(runtime().wg, ["show", device, "dump"])
        return try TunnelStatistics(name: active.name, dump: output)
    }

    private func sessionSource(_ name: InterfaceName) throws -> Data {
        let directory = try directory()
        let file = runtimeName(name) + ".conf"
        if try directory.exists("sessions") {
            let sessions = try directory.child("sessions")
            if try sessions.exists(file) { return try sessions.read(file, maximumBytes: ConfigurationParser.maximumBytes, mode: 0o600) }
        }
        return try ConfigurationRuntimeSource.render(ConfigurationStore(installation: installation, lockOperations: lockOperations).readSource(name))
    }

    private func prepareStopSnapshot(_ active: ActiveTunnel) throws {
        let directory = try directory()
        if try !directory.exists("sessions") { _ = try directory.makeDirectory("sessions", mode: 0o700) }
        let sessions = try directory.child("sessions")
        let file = runtimeName(active.name) + ".conf"
        guard try !sessions.exists(file) else { return }
        let source = try sessionSource(active.name)
        guard ConfigurationRevision.digest(source) == (active.executionRevision ?? active.revision) else { throw TunnelFailure.unconfirmed }
        _ = try sessions.write(file, data: source, mode: 0o600)
    }

    private func execute(_ command: CommandDiagnostic.Command, name: InterfaceName, runtime: WireGuardRuntime,
                         path: String, timeout: TimeInterval, cancelled: () -> Bool = { false }) throws {
        let journal = HelperEventJournal(path: installation.bindingDirectoryPath)
        let started = ProcessInfo.processInfo.systemUptime
        var observed = false
        do {
            _ = try WireGuardRuntime.execute(runtime.bash, [runtime.wgQuick.path, command.rawValue, path],
                environment: environment(runtime), timeout: timeout, cancelled: cancelled) { result, seconds in
                    observed = true
                    let outcome: CommandDiagnostic.Outcome = result.cancelled ? .cancelled : result.timedOut ? .timedOut :
                        result.outputLimitExceeded ? .outputLimitExceeded : result.status == 0 ? .succeeded : .failed
                    journal.record(.commandCompleted, source: .wireguard, interface: name,
                        diagnostic: CommandDiagnostic(command: command, outcome: outcome, exitStatus: result.status,
                            durationMilliseconds: Int(seconds * 1000), standardOutput: String(decoding: result.output, as: UTF8.self),
                            standardError: String(decoding: result.errorOutput, as: UTF8.self)))
                }
        } catch {
            if !observed {
                journal.record(.commandCompleted, source: .wireguard, interface: name,
                    diagnostic: CommandDiagnostic(command: command, outcome: .launchFailed, exitStatus: nil,
                        durationMilliseconds: Int((ProcessInfo.processInfo.systemUptime - started) * 1000), standardError: error.localizedDescription))
            }
            throw error
        }
    }

    private func runtime() throws -> WireGuardRuntime { try WireGuardRuntime.load(directory: runtimeDirectory ?? root.appendingPathComponent("tools")) }
    private func directory() throws -> OwnedDirectory { try OwnedDirectory(fd: open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), owner: 0, restricted: true) }
    private func lock() throws -> HelperOperationLock? {
        guard lockOperations else { return nil }
        let directory = try OwnedDirectory(fd: open("/Library/PrivilegedHelperTools", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), owner: 0)
        return try HelperOperationLock(directory: directory, exclusive: false)
    }
    private func runtimeName(_ name: InterfaceName) -> String {
        if installation.appIdentifier == HelperServiceIdentity.appIdentifier { return name.value }
        return "wp" + String(ConfigurationRevision.digest(Data((installation.appIdentifier + "/" + name.value).utf8)).prefix(10))
    }
    private func device(for name: InterfaceName) throws -> String? {
        try Self.mappedDevice(in: URL(fileURLWithPath: "/var/run/wireguard"), name: runtimeName(name))
    }
    static func mappedDevice(in directory: URL, name: String, owner: uid_t = 0) throws -> String? {
        let path = directory.appendingPathComponent(name + ".name").path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TunnelFailure.unavailable }
        defer { close(fd) }
        let info = try OwnedDirectory.metadata(fd)
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 64 else { throw TunnelFailure.unavailable }
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = read(fd, &bytes, bytes.count)
        guard count >= 0 else { throw TunnelFailure.unavailable }
        let value = String(decoding: bytes.prefix(count), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("utun"), !value.dropFirst(4).isEmpty, value.dropFirst(4).allSatisfy(\.isNumber) else { throw TunnelFailure.unavailable }
        var socket = stat()
        let socketPath = directory.appendingPathComponent(value + ".sock").path
        if lstat(socketPath, &socket) != 0 {
            if errno == ENOENT { return nil }
            throw TunnelFailure.unavailable
        }
        guard socket.st_uid == owner, socket.st_mode & S_IFMT == S_IFSOCK else { throw TunnelFailure.unavailable }
        return value
    }
    /// wg-quick authenticates its name file against the socket's modification time.
    /// Restore that execution metadata only after the caller has verified the live public key.
    static func restoreMapping(in url: URL, name: String, device: String, owner: uid_t = 0) throws {
        _ = try InterfaceName(name)
        guard device.hasPrefix("utun"), !device.dropFirst(4).isEmpty, device.dropFirst(4).allSatisfy(\.isNumber) else { throw TunnelFailure.unconfirmed }
        let directory = try OwnedDirectory(fd: open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), owner: owner)
        var socket = stat()
        guard fstatat(directory.fd, device + ".sock", &socket, AT_SYMLINK_NOFOLLOW) == 0,
              socket.st_uid == owner, socket.st_mode & S_IFMT == S_IFSOCK else { throw TunnelFailure.unconfirmed }
        let file = name + ".name"
        if try directory.exists(file) {
            let value = try directory.read(file, maximumBytes: 64)
            guard String(decoding: value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == device else { throw TunnelFailure.unconfirmed }
        } else {
            let temporary: OwnedFileSystemEntry
            do { temporary = try directory.write(".mapping-" + UUID().uuidString, data: Data((device + "\n").utf8), mode: 0o600) }
            catch let failure as FileWriteFailure { _ = failure.object.remove(); throw failure }
            var published = false
            defer { if !published { _ = temporary.remove() } }
            try temporary.publish(to: directory, name: file)
            published = true
        }
        let fd = openat(directory.fd, file, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TunnelFailure.unconfirmed }
        defer { close(fd) }
        var times = [socket.st_atimespec, socket.st_mtimespec]
        guard futimens(fd, &times) == 0, fsync(fd) == 0, fsync(directory.fd) == 0 else { throw TunnelFailure.unconfirmed }
    }

    private func interfaces(_ runtime: WireGuardRuntime) throws -> Set<String> {
        Set(try WireGuardRuntime.execute(runtime.wg, ["show", "interfaces"]).split(whereSeparator: \.isWhitespace).map(String.init))
    }
    private func environment(_ runtime: WireGuardRuntime) -> [String: String] {
        ["PATH": runtime.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "WG_QUICK_USERSPACE_IMPLEMENTATION": runtime.directory.appendingPathComponent("wireguard-go").path]
    }
}
