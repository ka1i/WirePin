import Foundation
import Testing
@testable import WirePinCore

struct EventLogPresentationTests {
    @Test func legacyEventsWithoutAnActionRemainReadable() throws {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","date":0,"source":"helper","event":"operationFailed"}"#.utf8)
        let entry = try JSONDecoder().decode(LogEntry.self, from: data)
        #expect(entry.action == nil)
        #expect(entry.event == .operationFailed)
        #expect(entry.line.hasSuffix("操作失败"))
    }

    @Test func failureRetainsItsActionAfterPersistence() throws {
        let entry = LogEntry(source: .helper, event: .operationFailed, interface: try InterfaceName("wg0"), action: .importConfiguration)
        let saved = try JSONDecoder().decode(LogEntry.self, from: JSONEncoder().encode(entry))
        #expect(saved.action == .importConfiguration)
        #expect(saved.line.hasSuffix("导入配置失败 · wg0"))
        let uncertain = LogEntry(source: .helper, event: .stateUnconfirmed, action: .restartHelper)
        #expect(uncertain.line.hasSuffix("重启助手结果未确认"))
        #expect(!uncertain.line.contains("失败"))
    }

    @Test func connectionRequestAndExecutionHaveDistinctMessages() throws {
        let name = try InterfaceName("wg0")
        let date = Date(timeIntervalSince1970: 0)
        let requested = LogEntry(date: date, source: .app, event: .connecting, interface: name)
        let executing = LogEntry(date: date, source: .wireguard, event: .connecting, interface: name)
        #expect(requested.line == "[1970-01-01T00:00:00Z] [WirePin] 请求连接接口 · wg0")
        #expect(executing.line == "[1970-01-01T00:00:00Z] [WireGuard] 正在连接接口 · wg0")
    }

    @Test func commandSummaryOwnsEveryOutputLine() throws {
        let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 20,
            standardOutput: "first\nsecond", standardError: "denied\nretry")
        let entry = LogEntry(date: Date(timeIntervalSince1970: 0), source: .wireguard, event: .commandCompleted,
            interface: try InterfaceName("wg0"), diagnostic: diagnostic)
        #expect(entry.line == """
        [1970-01-01T00:00:00Z] [WireGuard] wg-quick up 失败 · wg0 · 20 ms · 退出码 1
          stdout | first
          stdout | second
          stderr | denied
          stderr | retry
        """)
    }

    @Test(arguments: [
        (LogSource.app, "WirePin", "隧舟 App 已启动"),
        (.helper, "Helper", "助手已启动"),
        (.wireguard, "WireGuard", "运行工具已启动")
    ])
    func startupIdentifiesItsSource(source: LogSource, label: String, message: String) throws {
        let entry = LogEntry(date: Date(timeIntervalSince1970: 0), source: source, event: .started)
        #expect(entry.line == "[1970-01-01T00:00:00Z] [\(label)] \(message)")
        #expect(try JSONDecoder().decode(LogEntry.self, from: JSONEncoder().encode(entry)) == entry)
    }
}
