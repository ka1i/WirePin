import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class HelperHealthModel {
    // One initial attempt and at most three retries share the automatic polling budget.
    private static let maximumConsecutiveFailures = 4
    private static let healthyCheckInterval: Duration = .seconds(30)
    private static let retryInterval: Duration = .seconds(3)

    enum State: Equatable {
        case unchecked, checking, responding
        case failed(HelperClientError)
    }

    private(set) var state: State = .unchecked
    /// Retained during periodic checks; explicit invalidation clears the result.
    private(set) var lastCompletedState: State?
    private(set) var installationPresence: HelperInstallationPresence = .unknown
    private(set) var runtimeVersions: WireGuardRuntimeVersions?
    private(set) var showsCheckProgress = false
    /// Invalidates runtime replies started before a health failure or service change.
    @ObservationIgnored private(set) var availabilityRevision = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var nextAutomaticCheckAt: ContinuousClock.Instant?
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let check: @Sendable () async throws -> HelperHealthObservation
    @ObservationIgnored private let record: @MainActor (LogEvent, LogAction) -> Void
    @ObservationIgnored private let inspectInstallation: () -> HelperInstallationPresence

    var displayState: State {
        state == .checking ? lastCompletedState ?? .checking : state
    }

    var serviceStatus: HelperServiceStatus {
        HelperServiceStatus(health: displayState, installation: installationPresence)
    }

    var statusTone: StatusTone { serviceStatus.tone }

    init(record: @escaping @MainActor (LogEvent, LogAction) -> Void = { _, _ in },
         inspectInstallation: @escaping () -> HelperInstallationPresence = { .unknown },
         now: @escaping () -> ContinuousClock.Instant = { .now },
         check: @escaping @Sendable () async throws -> HelperHealthObservation) {
        self.record = record
        self.inspectInstallation = inspectInstallation
        self.now = now
        self.check = check
    }

    convenience init() {
        let record: @MainActor (LogEvent, LogAction) -> Void = { LogModel.shared.record($0, action: $1) }
        guard let identifier = Bundle.main.bundleIdentifier,
              let installation = try? HelperInstallation(appIdentifier: identifier) else {
            self.init(record: record) { throw HelperClientError.peerRejected }
            return
        }
        let client = try? HelperHealthClient(
            expectedHelper: ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: BuiltHelperIdentity.cdhash),
            serviceName: installation.serviceLabel
        )
        self.init(record: record, inspectInstallation: {
            .observe(paths: [installation.helperPath, installation.daemonPath, installation.bindingDirectoryPath],
                     stagingPath: installation.stagingDirectoryPath)
        }) {
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.checkHealth()
        }
    }

    func invalidate() {
        generation += 1
        availabilityRevision += 1
        consecutiveFailures = 0
        checkTask?.cancel()
        nextAutomaticCheckAt = nil
        showsCheckProgress = false
        state = .unchecked
        lastCompletedState = nil
        installationPresence = .unknown
        runtimeVersions = nil
    }

    func recheck() async {
        consecutiveFailures = 0
        await refresh()
    }

    func refreshAutomatically() async {
        if let nextAutomaticCheckAt, now() < nextAutomaticCheckAt { return }
        await refresh(showProgress: lastCompletedState == nil)
    }

    func refresh() async {
        await refresh(showProgress: true)
    }

    private func refresh(showProgress: Bool) async {
        guard !Task.isCancelled else { return }
        if state == .checking, let task = checkTask {
            if showProgress { showsCheckProgress = true }
            await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            return
        }
        guard consecutiveFailures < Self.maximumConsecutiveFailures else { return }
        self.generation += 1
        let generation = self.generation
        let previous = checkTask
        state = .checking
        showsCheckProgress = showProgress
        // Share the complete check, including state publication, with manual refreshes.
        let task = Task {
            if let previous { await previous.value }
            await completeCheck(generation: generation)
        }
        checkTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func completeCheck(generation: Int) async {
        guard generation == self.generation else { return }
        defer {
            if generation == self.generation {
                checkTask = nil
                showsCheckProgress = false
            }
        }
        do {
            try Task.checkCancellation()
            let observation = try await check()
            guard generation == self.generation else { return }
            try Task.checkCancellation()
            consecutiveFailures = 0
            installationPresence = inspectInstallation()
            state = .responding
            lastCompletedState = state
            runtimeVersions = observation.runtimeVersions
            nextAutomaticCheckAt = now().advanced(by: Self.healthyCheckInterval)
        } catch is CancellationError {
            guard generation == self.generation else { return }
            state = lastCompletedState ?? .unchecked
        } catch {
            guard generation == self.generation else { return }
            guard !Task.isCancelled else { state = lastCompletedState ?? .unchecked; return }
            consecutiveFailures += 1
            availabilityRevision += 1
            let previous = lastCompletedState
            installationPresence = inspectInstallation()
            state = .failed(error as? HelperClientError ?? .transportFailure)
            lastCompletedState = state
            nextAutomaticCheckAt = now().advanced(by: Self.retryInterval)
            switch previous {
            case .failed?: break
            default: record(.operationFailed, .checkHelper)
            }
        }
    }

    var description: String {
        serviceStatus.detail
    }
}
