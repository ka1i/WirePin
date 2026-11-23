import Foundation
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct MenuBarPresentationTests {
    @Test func allowedAddressesUseOnlyTheCurrentRuntimeSample() throws {
        let now = Date(timeIntervalSince1970: 100)
        let name = try InterfaceName("wg0")
        let active = ActiveTunnel(name: name, device: "utun1", revision: "saved-revision",
                                  startedAt: now.addingTimeInterval(-20))
        let snapshot = TunnelSnapshot(active: active, state: .active)
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        let dump = "private\tpublic\t51820\toff\n\(key)\tsecret\t(none)\t10.8.0.0/16,::/0,192.168.0.0/16\t0\t0\t0\t0"
        let sample = try TunnelStatistics(name: name, dump: dump, sampledAt: now)
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: sample, unavailable: false, at: now) == "10.8.0.0/16、::/0…")
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: sample, unavailable: true, at: now) == nil)
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: sample, unavailable: false, at: now.addingTimeInterval(11)) == nil)
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: sample, unavailable: false, at: now.addingTimeInterval(-1)) == nil)
        #expect(MenuBarPresentation.allowedAddresses(for: .init(), statistics: sample, unavailable: false, at: now) == nil)
        let other = try TunnelStatistics(name: InterfaceName("wg1"), dump: dump, sampledAt: now)
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: other, unavailable: false, at: now) == nil)
        let oldConnection = try TunnelStatistics(name: name, dump: dump, sampledAt: now.addingTimeInterval(-21))
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: oldConnection, unavailable: false, at: now) == nil)
        var unknown = snapshot
        unknown.state = .unknown
        #expect(MenuBarPresentation.allowedAddresses(for: unknown, statistics: sample, unavailable: false, at: now) == nil)
    }

    @Test func absentAllowedIPsAreUnknownRatherThanEmpty() throws {
        let now = Date(timeIntervalSince1970: 100)
        let name = try InterfaceName("wg0")
        let snapshot = TunnelSnapshot(active: ActiveTunnel(name: name, device: "utun1", revision: "revision", startedAt: now.addingTimeInterval(-10)), state: .active)
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        let sample = try TunnelStatistics(name: name, dump: "private\tpublic\t0\toff\n\(key)\tsecret\t(none)\t(none)\t0\t0\t0\t0", sampledAt: now)
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: sample, unavailable: false, at: now) == "未设置")
        var payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any])
        var peers = try #require(payload["peers"] as? [[String: Any]])
        peers[0].removeValue(forKey: "allowedIPs")
        payload["peers"] = peers
        let unknown = try JSONDecoder().decode(TunnelStatistics.self, from: JSONSerialization.data(withJSONObject: payload))
        #expect(MenuBarPresentation.allowedAddresses(for: snapshot, statistics: unknown, unavailable: false, at: now) == nil)
    }

    @Test(arguments: [HelperHealthModel.State.unchecked, .checking, .responding])
    func initialUnconfirmedStatusDoesNotLookLikeAnError(_ health: HelperHealthModel.State) {
        #expect(StatusTone.tunnel(for: .unknown, observation: .pending, health: health) == .neutral)
    }

    @Test func lostStatusReplyWarnsEvenWhenTheHealthCheckSucceeds() {
        #expect(StatusTone.tunnel(for: .unknown, observation: .failed, health: .responding) == .warning)
        #expect(StatusTone.tunnel(for: .unknown, observation: .pending, health: .failed(.timedOut)) == .warning)
    }

    @Test func aNewConnectionAttemptDoesNotKeepThePreviousFailureColor() {
        #expect(StatusTone.tunnel(for: .connecting, observation: .received, health: .failed(.timedOut)) == .information)
        #expect(StatusTone.tunnel(for: .active, observation: .received, health: .responding) == .success)
    }

    @Test(arguments: [HelperClientError.timedOut, .connectionInvalidated, .peerRejected, .invalidReply])
    func failedHealthCheckDoesNotInventMissingInstallation(_ error: HelperClientError) {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .failed(error), installation: .unknown),
            listState: .unavailable, configurationCount: 0, feedback: StatusMessage("状态尚未确认", tone: .warning))
        guard case .notice(let notice) = presentation.content else {
            Issue.record("A failed health check must present one warning")
            return
        }
        #expect(!notice.title.contains("未安装"))
        #expect(notice.detail != nil)
    }

    @Test func missingInstallationNeedsFilesystemEvidence() {
        let missing = MenuBarPresentation(helperStatus: .init(health: .failed(.connectionInvalidated), installation: .missing),
            listState: .unavailable, configurationCount: 0, feedback: nil)
        guard case .notice(let notice) = missing.content else {
            Issue.record("A missing installation must explain how to proceed")
            return
        }
        #expect(notice.title.contains("未安装"))

        let responding = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .missing),
            listState: .loaded, configurationCount: 0, feedback: nil)
        #expect(responding.content == .empty)
    }

    @Test func recoveryRemovesWarningWithoutKeepingOldText() {
        let failed = MenuBarPresentation(helperStatus: .init(health: .failed(.timedOut), installation: .present),
            listState: .loaded, configurationCount: 1, feedback: StatusMessage("无法核实当前隧道状态", tone: .warning))
        guard case .notice = failed.content else { Issue.record("Expected a warning"); return }
        let recovered = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 1, feedback: nil)
        #expect(recovered.content == .interfaces(nil))
    }

    @Test func operationFailureKeepsInterfacesAndAppearsOnlyOnce() {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 2, feedback: StatusMessage("连接失败，请重新检测。", tone: .error))
        guard case .interfaces(let warning) = presentation.content else {
            Issue.record("Operation failures must not hide the interface list")
            return
        }
        #expect(warning?.detail == "连接失败，请重新检测。")
        #expect(warning?.tone == .error)
    }

    @Test func loadingAndEmptyConfigurationsAreNotErrors() {
        let checking = MenuBarPresentation(helperStatus: .init(health: .checking, installation: .unknown),
            listState: .idle, configurationCount: 0, feedback: nil)
        #expect(checking.content == .checking)
        let loading = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loading, configurationCount: 0, feedback: nil)
        #expect(loading.content == .loadingConfigurations)
        let empty = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 0, feedback: nil)
        #expect(empty.content == .empty)
    }

    @Test func listFailureIsNotAnEmptyConfigurationDirectory() {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .unavailable, configurationCount: 0, listError: "读取配置失败。", feedback: nil)
        guard case .notice(let notice) = presentation.content else {
            Issue.record("A failed read must not claim the directory is empty")
            return
        }
        #expect(notice.detail == "读取配置失败。")
    }

    @Test func emptyListDoesNotHideUnconfirmedTunnelState() {
        let presentation = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 0, feedback: StatusMessage("当前仍有运行的隧道，状态尚未确认。", tone: .warning))
        guard case .notice(let notice) = presentation.content else {
            Issue.record("A current tunnel warning must not disappear behind the empty state")
            return
        }
        #expect(notice.detail?.contains("尚未确认") == true)
        #expect(notice.tone == .warning)
    }

    @Test func invalidConfigurationsAreNotAnEmptyDirectory() throws {
        let invalid = try UnavailableConfiguration(fileName: "office.conf", failure: .invalidConfiguration)
        let presentation = MenuBarPresentation(helperStatus: .init(health: .responding, installation: .present),
            listState: .loaded, configurationCount: 0, unavailableConfigurations: [invalid], feedback: nil)
        guard case .notice(let notice) = presentation.content else {
            Issue.record("Invalid configurations must be explained, not hidden as an empty directory")
            return
        }
        #expect(notice.detail?.contains("office.conf") == true)
    }

    @Test func summaryNamesTheActiveInterfaceInsteadOfAnOldTarget() throws {
        let active = try InterfaceName("office")
        let snapshot = TunnelSnapshot(active: ActiveTunnel(name: active, device: "utun7", revision: "revision", startedAt: .now),
            state: .active, target: try InterfaceName("oldtarget"))
        #expect(MenuBarPresentation.summary(for: snapshot).subject == active)
    }

    @Test(arguments: [TunnelState.connecting, .switching])
    func summaryNamesTheTargetDuringAConnectionChange(_ state: TunnelState) throws {
        let target = try InterfaceName("office")
        let active = ActiveTunnel(name: try InterfaceName("home"), device: "utun7", revision: "revision", startedAt: .now)
        let snapshot = TunnelSnapshot(active: active, state: state, target: target)
        #expect(MenuBarPresentation.summary(for: snapshot).subject == target)
    }

    @Test func inactiveSummaryDoesNotNameAnOldTarget() throws {
        let snapshot = TunnelSnapshot(state: .inactive, target: try InterfaceName("office"))
        #expect(MenuBarPresentation.summary(for: snapshot).subject == nil)
    }

    @Test func failedOperationStillShowsTheSurvivingActiveInterface() throws {
        let active = ActiveTunnel(name: try InterfaceName("home"), device: "utun7", revision: "revision", startedAt: .now)
        let snapshot = TunnelSnapshot(active: active, state: .failed, target: try InterfaceName("office"), failure: "连接失败")
        let summary = MenuBarPresentation.summary(for: snapshot)
        #expect(summary.state == .active)
        #expect(summary.subject == active.name)
    }
}
