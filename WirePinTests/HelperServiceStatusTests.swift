import Foundation
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct HelperServiceStatusTests {
    @Test func stagingResidueIsSharedBySettingsAndMenu() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stage = directory.appendingPathComponent(".helper.install")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        let paths = [directory.appendingPathComponent("helper").path]
        let health = HelperHealthModel(inspectInstallation: {
            .observe(paths: paths, stagingPath: stage.path)
        }) { throw HelperClientError.transportFailure }
        await health.refresh()
        #expect(health.installationPresence == .residue)
        #expect(health.serviceStatus == .needsRepair)
        #expect(health.statusTone == .warning)
        let menu = MenuBarPresentation(helperStatus: health.serviceStatus, listState: .unavailable,
            configurationCount: 0, feedback: nil)
        guard case .notice(let notice) = menu.content else {
            Issue.record("Incomplete installation must offer repair")
            return
        }
        #expect(notice.title == health.serviceStatus.headline)
        #expect(notice.detail == health.description)
        try FileManager.default.removeItem(at: stage)
        await health.recheck()
        #expect(health.serviceStatus == .notInstalled)
    }

    @Test func confirmedAbsenceIsSharedBySettingsAndMenu() async {
        let health = HelperHealthModel(inspectInstallation: { .missing }) { throw HelperClientError.transportFailure }
        await health.refresh()
        #expect(health.serviceStatus == .notInstalled)
        #expect(health.serviceStatus.label == "未安装")
        let menu = MenuBarPresentation(helperStatus: health.serviceStatus, listState: .unavailable,
            configurationCount: 0, feedback: nil)
        guard case .notice(let notice) = menu.content else {
            Issue.record("Missing helper must have an actionable notice")
            return
        }
        #expect(notice.title == health.serviceStatus.headline)
        #expect(notice.detail == health.description)
        #expect(notice.tone == health.statusTone)
    }

    @Test(arguments: [HelperInstallationPresence.present, .unknown])
    func connectionFailureCannotInventMissingInstallation(_ presence: HelperInstallationPresence) async {
        let health = HelperHealthModel(inspectInstallation: { presence }) { throw HelperClientError.transportFailure }
        await health.refresh()
        #expect(health.serviceStatus == .unreachable(.transportFailure))
        #expect(health.serviceStatus.label == "无法连接")
        #expect(!health.description.contains("未安装"))
    }

    @Test func respondingServiceOverridesMissingFiles() async {
        let health = HelperHealthModel(inspectInstallation: { .missing }) {
            HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        }
        await health.refresh()
        #expect(health.serviceStatus == .responding)
        #expect(health.statusTone == .success)
    }

    @Test(arguments: [HelperClientError.peerRejected, .invalidReply, .remoteFailure(.unsupportedVersion)])
    func verificationFailureOverridesMissingFiles(_ error: HelperClientError) async {
        let health = HelperHealthModel(inspectInstallation: { .missing }) { throw error }
        await health.refresh()
        #expect(health.serviceStatus == .verificationFailed(error))
        #expect(health.serviceStatus.label == "验证失败")
        #expect(health.statusTone == .error)
    }

    @Test(arguments: [HelperClientError.remoteFailure(.deadlineExpired), .remoteFailure(.capacityExceeded)])
    func temporaryRemoteRejectionLeavesHealthUnconfirmed(_ error: HelperClientError) async {
        let health = HelperHealthModel(inspectInstallation: { .missing }) { throw error }
        await health.refresh()
        #expect(health.serviceStatus == .unconfirmed(error))
        #expect(health.statusTone == .warning)
    }

    @Test(arguments: [false, true])
    func cancelledRecheckPreservesInstallationEvidence(fails: Bool) async throws {
        let replies = DeferredReply<HelperHealthObservation>()
        var requests = replies.requests.makeAsyncIterator()
        var presence = HelperInstallationPresence.missing
        var inspections = 0
        let health = HelperHealthModel(inspectInstallation: {
            inspections += 1
            return presence
        }) { try await replies.value() }

        let first = Task { await health.refresh() }
        let initial = try #require(await requests.next())
        initial.resume(throwing: HelperClientError.transportFailure)
        await first.value
        #expect(health.serviceStatus == .notInstalled)

        presence = .present
        let recheck = Task { await health.recheck() }
        let pending = try #require(await requests.next())
        #expect(health.serviceStatus == .notInstalled)
        recheck.cancel()
        if fails { pending.resume(throwing: HelperClientError.transportFailure) }
        else {
            pending.resume(returning: HelperHealthObservation(requestID: UUID(), serviceInstanceID: UUID(), sequence: 1,
                observedAt: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1)))
        }
        await recheck.value
        #expect(health.serviceStatus == .notInstalled)
        #expect(health.installationPresence == .missing)
        #expect(inspections == 1)
    }

    @Test func recheckRefreshesInstallationEvidence() async {
        var presence = HelperInstallationPresence.missing
        let health = HelperHealthModel(inspectInstallation: { presence }) { throw HelperClientError.connectionInvalidated }
        await health.refresh()
        #expect(health.serviceStatus == .notInstalled)
        presence = .present
        await health.recheck()
        #expect(health.serviceStatus == .unreachable(.connectionInvalidated))
        health.invalidate()
        #expect(health.installationPresence == .unknown)
        #expect(health.serviceStatus == .unchecked)
    }

    @Test func remainingInstallationFileIsNotReportedAsMissing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let remaining = directory.appendingPathComponent("daemon.plist")
        try Data().write(to: remaining)
        let paths = [directory.appendingPathComponent("helper").path, remaining.path]
        let stage = directory.appendingPathComponent(".helper.install").path
        #expect(HelperInstallationPresence.observe(paths: paths, stagingPath: stage) == .present)
        try FileManager.default.removeItem(at: remaining)
        #expect(HelperInstallationPresence.observe(paths: paths, stagingPath: stage) == .missing)
        #expect(HelperInstallationPresence.observe(paths: [], stagingPath: stage) == .unknown)
    }
}
