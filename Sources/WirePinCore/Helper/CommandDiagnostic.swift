import Foundation

public struct CommandDiagnostic: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable { case up, down }
    public enum Outcome: String, Codable, Sendable { case succeeded, failed, cancelled, timedOut, outputLimitExceeded, launchFailed }
    public let command: Command
    public let outcome: Outcome
    public let exitStatus: Int32?
    public let durationMilliseconds: Int
    public let standardOutput: String
    public let standardError: String
    public let standardOutputTruncated: Bool
    public let standardErrorTruncated: Bool
    private static let maximumOutputBytes = 512

    public init(command: Command, outcome: Outcome, exitStatus: Int32?, durationMilliseconds: Int,
                standardOutput: String = "", standardError: String = "",
                standardOutputTruncated: Bool = false, standardErrorTruncated: Bool = false) {
        self.command = command; self.outcome = outcome; self.exitStatus = exitStatus
        self.durationMilliseconds = max(0, min(120_000, durationMilliseconds))
        let output = Self.redact(standardOutput)
        let error = Self.redact(standardError)
        self.standardOutput = output.text
        self.standardError = error.text
        self.standardOutputTruncated = standardOutputTruncated || output.truncated
        self.standardErrorTruncated = standardErrorTruncated || error.truncated
    }

    private enum CodingKeys: String, CodingKey {
        case command, outcome, exitStatus, durationMilliseconds, standardOutput, standardError
        case standardOutputTruncated, standardErrorTruncated
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let output = try values.decode(String.self, forKey: .standardOutput)
        let error = try values.decode(String.self, forKey: .standardError)
        guard output.utf8.count <= Self.maximumOutputBytes, error.utf8.count <= Self.maximumOutputBytes else { throw HelperProtocolError.messageTooLarge }
        self.init(command: try values.decode(Command.self, forKey: .command), outcome: try values.decode(Outcome.self, forKey: .outcome),
                  exitStatus: try values.decodeIfPresent(Int32.self, forKey: .exitStatus),
                  durationMilliseconds: try values.decode(Int.self, forKey: .durationMilliseconds), standardOutput: output, standardError: error,
                  standardOutputTruncated: try values.decodeIfPresent(Bool.self, forKey: .standardOutputTruncated) ?? false,
                  standardErrorTruncated: try values.decodeIfPresent(Bool.self, forKey: .standardErrorTruncated) ?? false)
    }

    public var line: String { formattedLine() }

    func formattedLine(interface: InterfaceName? = nil) -> String {
        let status: String = switch outcome {
        case .succeeded: "成功"
        case .failed: "失败"
        case .cancelled: "已取消"
        case .timedOut: "超时"
        case .outputLimitExceeded: "输出超出限制"
        case .launchFailed: "无法启动命令"
        }
        let summary = ["wg-quick \(command.rawValue) \(status)", interface?.value, "\(durationMilliseconds) ms",
                       exitStatus.map { "退出码 \($0)" }].compactMap { $0 }.joined(separator: " · ")
        var lines = [summary]
        for (stream, output, truncated) in [("stdout", standardOutput, standardOutputTruncated), ("stderr", standardError, standardErrorTruncated)] {
            if !output.isEmpty {
                lines += output.split(separator: "\n", omittingEmptySubsequences: false).map { "  \(stream) | \($0)" }
            }
            if truncated { lines.append("  \(stream) | … 输出过长，后续内容已省略") }
        }
        return lines.joined(separator: "\n")
    }

    private static func redact(_ text: String) -> (text: String, truncated: Bool) {
        let input = text.prefix(32_768)
        var truncated = input.endIndex != text.endIndex
        var value = String(input)
        for pattern in [
            #"(?im)(private[_ -]?key|preshared[_ -]?key)\s*[:=]?\s*[^\r\n]+"#,
            #"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{43}=(?![A-Za-z0-9+/])"#,
            #"\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?::[0-9]+)?(?:/[0-9]+)?"#,
            #"(?i)(?:[a-f0-9]{0,4}:){2,}[a-f0-9:.%]+"#,
            #"(?i)(?<![a-z0-9_.-])(?=[a-z0-9.-]*[a-z])(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.?(?::[0-9]+)?(?![a-z0-9_.-])"#,
            #"(?i)(?<![a-z0-9_.-])[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.?:[0-9]+(?![a-z0-9])"#,
            #"/[^\s\"'<>]+"#
        ] {
            value = value.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
        }
        // Resolver errors can echo a single-label hostname without its port.
        value = value.replacingOccurrences(of: #"(?i)(\bendpoint\s*[:=]\s*[\"'`<]?)[^\s\"'`<>]+"#,
            with: "$1[REDACTED]", options: .regularExpression)
        value = String(value.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" })
        var bounded = ""
        var byteCount = 0
        for character in value {
            let count = String(character).utf8.count
            guard byteCount + count <= maximumOutputBytes else { truncated = true; break }
            bounded.append(character)
            byteCount += count
        }
        return (bounded.trimmingCharacters(in: .whitespacesAndNewlines), truncated)
    }
}
