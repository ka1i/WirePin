import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class LogModel {
    enum Issue: Equatable {
        case readFailed, clearUnconfirmed
    }
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let issue: Issue
        let cause: HelperClientError?

        var tone: StatusTone { cause.map(StatusTone.operationFailure) ?? .warning }

        init(issue: Issue, cause: HelperClientError? = nil) {
            self.issue = issue
            self.cause = cause
        }
    }
    enum Availability: Equatable {
        case pending, ready, unavailable(Failure)
    }
    enum ClearResult {
        case cleared, unconfirmed, busy
    }

    static let shared = LogModel()
    private(set) var local: [LogEntry]
    private(set) var remote: [LogEntry] = []
    private(set) var availability: Availability = .pending
    private(set) var operation: LogOperation?
    private(set) var refreshGeneration: UInt64 = 0
    private let defaults: UserDefaults
    private let key = "WirePin.activity"
    @ObservationIgnored private let perform: @Sendable (LogOperation) async throws -> [LogEntry]

    init(defaults: UserDefaults = .standard, perform: @escaping @Sendable (LogOperation) async throws -> [LogEntry] = { try await LogModel.request($0) }) {
        self.defaults = defaults
        self.perform = perform
        local = Array((defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([LogEntry].self, from: $0) } ?? []).suffix(500))
    }
    var entries: [LogEntry] { (local + remote).sorted { $0.date > $1.date } }
    var text: String { entries.map(\.line).joined(separator: "\n") }
    var lineCount: Int {
        let snapshot = text
        return snapshot.isEmpty ? 0 : snapshot.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }
    var busy: Bool { operation != nil }
    var failure: Failure? {
        if case .unavailable(let failure) = availability { failure } else { nil }
    }
    var issue: Issue? {
        failure?.issue
    }
    var clearFailureTitle: String {
        switch failure?.cause {
        case .timedOut: "助手响应超时"
        case .peerRejected: "助手身份验证失败"
        case .invalidReply, .remoteFailure: "助手回复异常"
        case .clockFailure: "无法读取系统时钟"
        case .busy: "助手正在处理其他请求"
        case .connectionInterrupted: "助手连接中断"
        case .closed, .connectionInvalidated, .transportFailure: "无法连接助手"
        case nil: "未收到助手清空结果"
        }
    }
    var message: String? {
        switch issue {
        case .readFailed:
            entries.isEmpty ? "暂时无法确认助手日志，请使用右上角的刷新按钮重试。"
                : "当前显示已载入的记录，可使用右上角的刷新按钮重试。"
        case .clearUnconfirmed:
            remote.isEmpty ? "应用日志已清空；未收到助手清空结果，请检查助手状态。"
                : "应用日志已清空；未收到助手清空结果，保留上次读取的记录。"
        case nil: nil
        }
    }
    func record(_ event: LogEvent, interface: InterfaceName? = nil, action: LogAction? = nil) {
        local = Array((local + [LogEntry(source: .app, event: event, interface: interface, action: action)]).suffix(500))
        defaults.set(try? JSONEncoder().encode(local), forKey: key)
    }
    func refresh() async {
        guard !busy else { return }
        operation = .read
        defer { operation = nil }
        do {
            let entries = try await perform(.read)
            try Task.checkCancellation()
            remote = entries
            availability = .ready
        }
        catch is CancellationError { return }
        catch {
            guard !Task.isCancelled else { return }
            if issue != .readFailed { record(.operationFailed, action: .readHelperLogs) }
            availability = .unavailable(Failure(issue: .readFailed, cause: error as? HelperClientError))
        }
        refreshGeneration &+= 1
    }
    @discardableResult
    func clear() async -> ClearResult {
        guard !busy else { return .busy }
        operation = .clear; defer { operation = nil }
        local = []; defaults.removeObject(forKey: key)
        do {
            remote = try await perform(.clear)
            availability = .ready
            return .cleared
        } catch {
            availability = .unavailable(Failure(issue: .clearUnconfirmed, cause: error as? HelperClientError))
            return .unconfirmed
        }
    }
    private static func request(_ operation: LogOperation) async throws -> [LogEntry] {
        let request = try LogRequest(deadline: RequestDeadline.after(nanoseconds: HelperProtocolLimits.maximumRequestNanoseconds,
            from: ContinuousInstant(bootSessionID: SystemContinuousClock.bootSessionID(), continuousNanoseconds: SystemContinuousClock.continuousNanoseconds())), operation: operation)
        let client = try HelperRequestClient.live(method: .logs)
        let data = try await client.request(LogCodec.encode(request), id: request.requestID)
        let reply = try LogCodec.decode(LogReply.self, from: data)
        guard reply.requestID == request.requestID, reply.entries.count <= 500 else { throw HelperClientError.invalidReply }
        return reply.entries
    }
}
