import Darwin
import Foundation

enum HomebrewWireGuardTools {
    static let installCommand = "brew install wireguard-tools"
    static let supportedPrefixes = [URL(fileURLWithPath: "/opt/homebrew", isDirectory: true),
                                    URL(fileURLWithPath: "/usr/local", isDirectory: true)]

    enum Observation: Equatable, Sendable {
        case notDetected
        case incomplete(prefix: String, unavailableTools: [String])
        case mismatchedWireGuardTools(prefix: String)
        case detected(prefix: String, toolsVersion: String)
        case unreadable
    }

    enum FileObservation: Equatable, Sendable {
        case absent, unavailable, unreadable
        case found(version: String)
    }

    struct ToolFile: Equatable, Sendable {
        let name: String
        let path: String
        let status: FileObservation
    }

    struct Inspection: Equatable, Sendable {
        let summary: Observation
        let files: [ToolFile]
    }

    @concurrent static func inspect(prefixes: [URL] = supportedPrefixes) async -> Inspection {
        var partial: Observation?
        var unreadable = false
        var inspected: [ToolFile] = []
        for prefix in prefixes {
            let files = [("wg", "wireguard-tools"), ("wg-quick", "wireguard-tools"),
                         ("wireguard-go", "wireguard-go"), ("bash", "bash")].map { tool, formula in
                ToolFile(name: tool, path: prefix.appendingPathComponent("bin/\(tool)").path,
                         status: inspect(tool: tool, formula: formula, prefix: prefix))
            }
            inspected += files
            let missing = files.compactMap { file -> String? in
                if case .found = file.status { return nil }
                return file.name
            }
            if missing.isEmpty, let wg = files.first(where: { $0.name == "wg" }), case .found(let version) = wg.status {
                if files.first(where: { $0.name == "wg-quick" })?.status == wg.status {
                    return Inspection(summary: .detected(prefix: prefix.path, toolsVersion: version), files: files)
                }
                if partial == nil { partial = .mismatchedWireGuardTools(prefix: prefix.path) }
                continue
            }
            if files.contains(where: { $0.status == .unreadable }) { unreadable = true }
            if partial == nil, files.contains(where: { $0.status != .absent && $0.status != .unreadable }) {
                partial = .incomplete(prefix: prefix.path, unavailableTools: missing)
            }
        }
        return Inspection(summary: unreadable ? .unreadable : partial ?? .notDetected, files: inspected)
    }

    private static func inspect(tool: String, formula: String, prefix: URL) -> FileObservation {
        let linked = prefix.appendingPathComponent("bin").appendingPathComponent(tool)
        var linkedInfo = stat()
        guard lstat(linked.path, &linkedInfo) == 0 else {
            return errno == ENOENT ? .absent : .unreadable
        }
        let resolved = linked.resolvingSymlinksInPath().standardizedFileURL
        let cellar = prefix.appendingPathComponent("Cellar").resolvingSymlinksInPath().standardizedFileURL
        let components = resolved.pathComponents
        let root = cellar.pathComponents
        guard components.starts(with: root), components.count == root.count + 4,
              components[root.count] == formula,
              components[root.count + 2] == "bin", components.last == tool else { return .unavailable }
        var info = stat()
        guard stat(resolved.path, &info) == 0 else {
            return errno == ENOENT ? .unavailable : .unreadable
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o111 != 0 else { return .unavailable }
        let raw = components[root.count + 1]
        let version = raw.utf8.count <= 48 && raw.utf8.first.map { (48...57).contains($0) } == true &&
            raw.utf8.allSatisfy { (48...57).contains($0) || $0 == 46 || $0 == 95 || $0 == 45 }
        if formula == "wireguard-tools", !version { return .unavailable }
        if tool == "bash" {
            guard version, let major = Int(raw.prefix(while: { $0.isNumber })), major >= 4 else { return .unavailable }
        }
        return .found(version: version ? raw : "未知")
    }
}
