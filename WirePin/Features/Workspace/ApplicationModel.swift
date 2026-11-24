import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class ApplicationModel {
    enum StatusObservation {
        case pending, received, failed
    }

    static let shared = ApplicationModel()
    let configurations: ConfigurationWorkspaceModel
    let helper: HelperModel
    private(set) var tunnel = TunnelSnapshot(state: .unknown)
    // A received .unknown is an unconfirmed runtime state, not the initial placeholder.
    private(set) var statusObservation: StatusObservation = .pending
    private(set) var submitting = false
    private(set) var quitting = false
    private(set) var feedback: StatusMessage?
    var message: String? { feedback?.text }
    private var tunnelFailureFeedback: StatusMessage? {
        tunnel.failure.map { StatusMessage($0, tone: tunnel.state == .failed ? .error : .warning) }
    }
    private(set) var statistics: TunnelStatistics?
    private(set) var rates: TunnelTransferRates?
    private(set) var statisticsUnavailable = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var requestGeneration = 0
    @ObservationIgnored private let exitRecovery = ExitRecovery()
    @ObservationIgnored private let perform: @Sendable (TunnelOperation) async throws -> TunnelSnapshot
    @ObservationIgnored private let sample: @Sendable () async throws -> TunnelStatistics?
    @ObservationIgnored private let record: @MainActor (LogEvent, InterfaceName?, LogAction?) -> Void

    init(configurations: ConfigurationWorkspaceModel = ConfigurationWorkspaceModel(),
         helper: HelperModel = HelperModel(),
         perform: @escaping @Sendable (TunnelOperation) async throws -> TunnelSnapshot = { try await HelperTunnelClient().perform($0) },
         sample: @escaping @Sendable () async throws -> TunnelStatistics? = { try await HelperTunnelClient().statistics() },
         record: @escaping @MainActor (LogEvent, InterfaceName?, LogAction?) -> Void = { LogModel.shared.record($0, interface: $1, action: $2) }) {
        self.configurations = configurations
        self.helper = helper
        self.perform = perform
        self.sample = sample
        self.record = record
    }

    var hasBlockingOperation: Bool {
        helper.isRunning || configurations.isImporting || configurations.isPerformingAction
    }

    func start() {
        guard watcher == nil else { return }
        record(.started, nil, nil)
        watcher = Task { [weak self] in
            await self?.configurations.refresh()
            await self?.refreshHelperAutomatically()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    while !Task.isCancelled {
                        guard self != nil else { return }
                        await self?.refreshHelperAutomatically()
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    }
                }
                group.addTask { [weak self] in
                    while !Task.isCancelled {
                        guard self != nil else { return }
                        await self?.refreshAutomatically()
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    }
                }
            }
        }
    }

    func refreshHelperAutomatically() async {
        guard !Task.isCancelled, !submitting, !quitting, !hasBlockingOperation else { return }
        await helper.health.refreshAutomatically()
    }

    func refreshAutomatically() async {
        guard !Task.isCancelled, !submitting, !quitting, !hasBlockingOperation else { return }
        switch helper.health.displayState {
        case .responding: await refresh()
        case .failed: markStatusUnavailable()
        case .unchecked, .checking: break
        }
    }

    func refresh() async {
        guard !submitting, !quitting else { return }
        requestGeneration += 1
        let generation = requestGeneration
        let availabilityRevision = helper.health.availabilityRevision
        defer {
            if isCurrent(generation), availabilityRevision != helper.health.availabilityRevision {
                markStatusUnavailable()
            }
        }
        do {
            let latest = try await perform(.status)
            guard isCurrent(generation), availabilityRevision == helper.health.availabilityRevision else { return }
            if latest.active?.name != tunnel.active?.name || latest.active?.startedAt != tunnel.active?.startedAt { statistics = nil; rates = nil }
            tunnel = latest
            statusObservation = .received
            feedback = tunnelFailureFeedback
            if exitRecovery.hasUnconfirmedExit {
                let notice = Self.recoveryNotice(for: tunnel)
                if feedback == nil {
                    feedback = StatusMessage(notice.message, tone: notice.confirmed && tunnel.active == nil ? .information : .warning)
                }
                if notice.confirmed { try? exitRecovery.clear() }
            }
            if tunnel.active != nil, tunnel.operationID == nil {
                do {
                    let next = try await sample()
                    guard isCurrent(generation), availabilityRevision == helper.health.availabilityRevision else { return }
                    if let next {
                        guard next.name == tunnel.active?.name else { return }
                        rates = TunnelTransferRates(previous: statistics, current: next)
                        statistics = next; statisticsUnavailable = false
                    } else { statisticsUnavailable = true }
                } catch {
                    guard isCurrent(generation), availabilityRevision == helper.health.availabilityRevision else { return }
                    statisticsUnavailable = true
                }
            } else { statistics = nil; rates = nil; statisticsUnavailable = false }
        }
        catch {
            guard isCurrent(generation), availabilityRevision == helper.health.availabilityRevision else { return }
            markStatusUnavailable()
        }
    }

    private func markStatusUnavailable() {
        requestGeneration += 1
        statusObservation = .failed
        statisticsUnavailable = true
        if tunnel.state != .unknown { record(.stateUnconfirmed, tunnel.active?.name, nil) }
        tunnel.state = .unknown
        feedback = StatusMessage("无法核实当前隧道状态，请检查可信后端助手。", tone: .warning)
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == requestGeneration && !submitting && !quitting
    }

    func state(for name: InterfaceName) -> TunnelState {
        if tunnel.target == name { return tunnel.state }
        if tunnel.active?.name == name { return tunnel.state == .unknown ? .unknown : .active }
        return tunnel.state == .unknown ? .unknown : .inactive
    }

    func statusTone(for name: InterfaceName) -> StatusTone {
        .tunnel(for: state(for: name), observation: statusObservation, health: helper.health.displayState)
    }

    func canOperate(_ name: InterfaceName) -> Bool {
        guard !submitting && !quitting else { return false }
        if tunnel.target == name, tunnel.operationID != nil { return true }
        return !helper.isRunning && !configurations.isPerformingAction &&
            helper.health.displayState == .responding && helper.health.runtimeVersions != nil &&
            (tunnel.state != .unknown || tunnel.active?.name == name) &&
            (tunnel.operationID == nil || tunnel.target == name)
    }

    func actionTitle(_ name: InterfaceName) -> String {
        if tunnel.target == name, tunnel.operationID != nil { return "取消" }
        if tunnel.active?.name == name { return "断开" }
        return tunnel.active == nil ? "连接" : "切换连接"
    }

    func toggle(_ name: InterfaceName) async {
        guard canOperate(name) else { return }
        let operation: TunnelOperation
        if tunnel.target == name, let id = tunnel.operationID { operation = .cancel(id) }
        else { operation = tunnel.active?.name == name ? .disconnect(name) : .connect(name) }
        requestGeneration += 1
        let event: LogEvent
        let action: LogAction
        switch operation {
        case .cancel: event = .cancelling; action = .cancel
        case .disconnect: event = .disconnecting; action = .disconnect
        default: event = .connecting; action = .connect
        }
        record(event, name, action)
        submitting = true
        defer { submitting = false }
        do {
            tunnel = try await perform(operation)
            statusObservation = .received
            feedback = tunnelFailureFeedback
        }
        catch {
            statusObservation = .failed
            tunnel.state = .unknown
            feedback = StatusMessage("操作结果未确认，请重新检测。", tone: .warning)
            record(.stateUnconfirmed, name, action)
        }
    }

    func stopForExit() async -> Bool {
        requestGeneration += 1
        quitting = true
        do {
            tunnel = try await perform(.stopForExit)
            statusObservation = .received
            return tunnel.active == nil && tunnel.state == .inactive
        } catch {
            statusObservation = .failed
            return false
        }
    }

    static func recoveryNotice(for snapshot: TunnelSnapshot) -> (message: String, confirmed: Bool) {
        if snapshot.state == .inactive, snapshot.active == nil {
            return ("上次退出未能确认断开，现已核实没有运行的隧道。", true)
        }
        if snapshot.state == .active, snapshot.active != nil {
            return ("上次退出未能确认断开，当前仍有运行的隧道。", true)
        }
        return ("上次退出未能确认断开，当前状态仍未确认，请检查助手诊断。", false)
    }
}
