import Foundation

public enum LogSource: String, Codable, Sendable {
    case app, helper, wireguard

    var displayName: String {
        switch self {
        case .app: "WirePin"
        case .helper: "Helper"
        case .wireguard: "WireGuard"
        }
    }
}

public enum LogAction: String, Codable, Sendable {
    case connect, disconnect, cancel
    case importConfiguration, renameConfiguration, saveConfiguration, deleteConfiguration
    case repairHelper, restartHelper, uninstallHelper
    case checkHelper, readHelperLogs

    var description: String {
        switch self {
        case .connect: "连接"
        case .disconnect: "断开"
        case .cancel: "取消操作"
        case .importConfiguration: "导入配置"
        case .renameConfiguration: "修改配置显示名称"
        case .saveConfiguration: "保存配置"
        case .deleteConfiguration: "删除配置"
        case .repairHelper: "安装或修复助手"
        case .restartHelper: "重启助手"
        case .uninstallHelper: "卸载助手"
        case .checkHelper: "助手探测"
        case .readHelperLogs: "助手日志读取"
        }
    }
}

public enum LogEvent: String, Codable, Sendable {
    case started, connecting, connected, disconnecting, disconnected, operationFailed
    case configurationChanged, maintenance, stateUnconfirmed, commandCompleted
    case configurationImported, configurationRenamed, configurationDeleted
    case cancelling, cancelled, helperInstalled, helperRepaired, helperRestarted, helperUninstalled
    public var message: String {
        switch self {
        case .commandCompleted: "运行命令已结束"
        case .started: "已启动"
        case .connecting: "正在连接接口"
        case .connected: "接口已连接"
        case .disconnecting: "正在断开接口"
        case .disconnected: "接口已断开"
        case .operationFailed: "操作失败"
        case .configurationChanged: "配置已更新"
        case .maintenance: "执行助手维护"
        case .stateUnconfirmed: "运行状态尚未确认"
        case .configurationImported: "配置已导入"
        case .configurationRenamed: "配置显示名称已修改"
        case .configurationDeleted: "配置已删除"
        case .cancelling: "正在取消操作"
        case .cancelled: "操作已取消"
        case .helperInstalled: "助手已安装"
        case .helperRepaired: "助手安装或修复完成"
        case .helperRestarted: "助手已重启"
        case .helperUninstalled: "助手已卸载"
        }
    }
}

/// Command output crosses this boundary only through bounded, redacted diagnostics.
public struct LogEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let source: LogSource
    public let event: LogEvent
    public let interface: InterfaceName?
    public let diagnostic: CommandDiagnostic?
    public let action: LogAction?
    public init(date: Date = Date(), source: LogSource, event: LogEvent, interface: InterfaceName? = nil,
                diagnostic: CommandDiagnostic? = nil, action: LogAction? = nil) {
        id = UUID(); self.date = date; self.source = source; self.event = event; self.interface = interface; self.diagnostic = diagnostic
        self.action = action
    }
    public var line: String {
        let prefix = "[\(date.ISO8601Format())] [\(source.displayName)] "
        if event == .commandCompleted, let diagnostic {
            return prefix + diagnostic.formattedLine(interface: interface)
        }
        return prefix + message + (interface.map { " · " + $0.value } ?? "") + (diagnostic.map { "\n" + $0.line } ?? "")
    }

    private var message: String {
        switch event {
        case .started:
            switch source {
            case .app: return "隧舟 App 已启动"
            case .helper: return "助手已启动"
            case .wireguard: return "运行工具已启动"
            }
        case .connecting where source == .app: return "请求连接接口"
        case .disconnecting where source == .app: return "请求断开接口"
        case .cancelling where source == .app: return "请求取消操作"
        case .operationFailed:
            return action.map { $0.description + "失败" } ?? event.message
        case .stateUnconfirmed:
            return action.map { $0.description + "结果未确认" } ?? event.message
        default: return event.message
        }
    }
}
public enum LogOperation: String, Codable, Sendable { case read, clear }
public struct LogRequest: Codable, Sendable {
    public let version: ProtocolVersion
    public let requestID: UUID
    public let deadline: RequestDeadline
    public let operation: LogOperation
    public init(requestID: UUID = UUID(), deadline: RequestDeadline, operation: LogOperation) {
        version = .current; self.requestID = requestID; self.deadline = deadline; self.operation = operation
    }
}
public struct LogReply: Codable, Sendable {
    public let requestID: UUID
    public let entries: [LogEntry]
    public init(requestID: UUID, entries: [LogEntry]) { self.requestID = requestID; self.entries = entries }
}

public enum LogCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data { try HelperMessageCodec.encodeMessage(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try HelperMessageCodec.decodeMessage(data) }
}
