import Foundation

public struct WireGuardRuntimeVersions: Codable, Equatable, Sendable {
    public let wireGuardTools: String
    public let wireguardGo: String
    public let bash: String

    public init(wireGuardTools: String, wireguardGo: String, bash: String) {
        self.wireGuardTools = wireGuardTools; self.wireguardGo = wireguardGo; self.bash = bash
    }
}

public enum RuntimeVersionParser {
    public static func parse(wg: String, go: String, bash: String) -> WireGuardRuntimeVersions? {
        func version(_ text: String, after marker: String) -> String? {
            guard let range = text.range(of: marker) else { return nil }
            return text[range.upperBound...].split(whereSeparator: { $0.isWhitespace || $0 == "," })
                .map(String.init).first { $0.first?.isNumber == true || ($0.hasPrefix("v") && $0.dropFirst().first?.isNumber == true) }
        }
        guard let tools = version(wg, after: "wireguard-tools"),
              let go = version(go, after: "wireguard-go"),
              let shell = version(bash, after: "version "),
              let major = Int(shell.prefix(while: \.isNumber)), major >= 4 else { return nil }
        return WireGuardRuntimeVersions(wireGuardTools: tools, wireguardGo: go, bash: shell)
    }
}
