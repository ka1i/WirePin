import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct ConfigurationDetailModelTests {
    private let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\nAddress = 10.0.0.1/24\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)

    @Test(arguments: [false, true])
    func explicitRefreshRetriesFailedDetailsWithUnchangedListRevision(listFails: Bool) async throws {
        let name = try InterfaceName("wg0"), source = source
        let record = try StoredConfiguration(interfaceName: name, source: source)
        let queries = Mutex(0)
        let workspace = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            let count = queries.withLock { $0 += 1; return $0 }
            if listFails && count == 2 { throw HelperClientError.timedOut }
            return ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) })
        let fetches = Mutex(0)
        let detail = ConfigurationDetailModel { name in
            if fetches.withLock({ $0 += 1; return $0 }) == 1 { throw HelperClientError.timedOut }
            return try ConfigurationDetails(interfaceName: name, source: source)
        }
        await workspace.refresh()
        let first = ConfigurationDetailRequest(interfaceName: name, revision: record.revision, refreshGeneration: workspace.refreshGeneration)
        await detail.load(first)
        #expect(detail.snapshot == nil)
        #expect(detail.error != nil)
        await workspace.refresh()
        let retry = ConfigurationDetailRequest(interfaceName: name, revision: record.revision, refreshGeneration: workspace.refreshGeneration)
        #expect(retry != first)
        // SwiftUI's task(id:) performs this reload only when its identity changes.
        if retry != first { await detail.load(retry) }
        #expect(workspace.configurations == [record])
        #expect(detail.snapshot?.configuration == record)
        #expect(detail.error == nil)
    }

    @Test func newerDetailsKeepTheirPublicKeyAddressesAndPeersInOneSnapshot() async throws {
        let name = try InterfaceName("wg0")
        let old = try StoredConfiguration(interfaceName: name, source: source)
        let updated = Data(String(decoding: source, as: UTF8.self)
            .replacingOccurrences(of: "PrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=", with: "PrivateKey = AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=")
            .replacingOccurrences(of: "10.0.0.1/24", with: "10.9.0.1/24")
            .replacingOccurrences(of: "PublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=", with: "PublicKey = AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM=").utf8)
        let expected = try ConfigurationDetails(interfaceName: name, source: updated)
        let model = ConfigurationDetailModel { _ in expected }
        await model.load(ConfigurationDetailRequest(interfaceName: name, revision: old.revision, refreshGeneration: 0))
        let snapshot = try #require(model.snapshot)
        #expect(snapshot.configuration.publicKey != old.publicKey)
        #expect(snapshot.configuration.revision == ConfigurationRevision.digest(updated))
        #expect(snapshot.addresses == ["10.9.0.1/24"])
        #expect(snapshot.peers.first?.publicKey == "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM=")
    }

    @Test func lateFailureCannotReplaceANewerDetailSnapshot() async throws {
        let source = source, first = try InterfaceName("wg0"), second = try InterfaceName("wg1")
        let gate = ConfigurationDetailFailureGate()
        let model = ConfigurationDetailModel { name in
            if name == first { await gate.suspend(); throw HelperClientError.timedOut }
            return try ConfigurationDetails(interfaceName: name, source: source)
        }
        let old = Task { await model.load(ConfigurationDetailRequest(interfaceName: first, revision: ConfigurationRevision.digest(source), refreshGeneration: 0)) }
        await gate.waitUntilSuspended()
        await model.load(ConfigurationDetailRequest(interfaceName: second, revision: ConfigurationRevision.digest(source), refreshGeneration: 0))
        await gate.resume()
        await old.value
        #expect(model.snapshot?.configuration.interfaceName == second)
        #expect(model.error == nil)
    }

    @Test func mismatchedDetailIdentityNeverBecomesVisible() async throws {
        let source = source
        let model = ConfigurationDetailModel { _ in try ConfigurationDetails(interfaceName: InterfaceName("other"), source: source) }
        await model.load(ConfigurationDetailRequest(interfaceName: try InterfaceName("wg0"), revision: ConfigurationRevision.digest(source), refreshGeneration: 0))
        #expect(model.snapshot == nil)
        #expect(model.error != nil)
    }
}

private actor ConfigurationDetailFailureGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    func suspend() async {
        await withCheckedContinuation {
            continuation = $0
            observer?.resume(); observer = nil
        }
    }
    func waitUntilSuspended() async {
        if continuation != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil }
}

@MainActor
struct ConfigurationListenPortTests {
    struct Case: Sendable {
        let configured: UInt16?
        let observed: UInt16?
        let active: Bool
        let value: String
        let configuredValue: String?
    }

    @Test(arguments: [
        Case(configured: nil, observed: nil, active: false, value: "自动分配", configuredValue: nil),
        Case(configured: 0, observed: nil, active: false, value: "自动分配", configuredValue: nil),
        Case(configured: 51820, observed: nil, active: false, value: "51820", configuredValue: nil),
        Case(configured: nil, observed: 43001, active: true, value: "43001", configuredValue: nil),
        Case(configured: 51820, observed: 43001, active: true, value: "43001", configuredValue: "51820"),
        Case(configured: 51820, observed: 51820, active: true, value: "51820", configuredValue: nil),
        Case(configured: 51820, observed: nil, active: true, value: "尚未确认", configuredValue: "51820"),
        Case(configured: nil, observed: nil, active: true, value: "尚未确认", configuredValue: nil),
        Case(configured: nil, observed: 0, active: true, value: "尚未分配", configuredValue: nil)
    ])
    func usesTheObservedPortWithoutMistakingConfigurationForRuntime(test: Case) throws {
        let port = test.configured.map { "ListenPort = \($0)\n" } ?? ""
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n\(port)[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let configuration = try ConfigurationDetails(interfaceName: InterfaceName("wg0"), source: source)
        let result = ConfigurationListenPortPresentation(configuration: configuration, observed: test.observed, active: test.active)
        #expect(result.value == test.value)
        #expect(result.configuredValue == test.configuredValue)
    }

    @Test func unavailableDetailsDoNotHideAnObservedPortOrClaimAutomaticAssignment() {
        let active = ConfigurationListenPortPresentation(configuration: nil, observed: 43001, active: true)
        #expect(active.value == "43001")
        #expect(active.configuredValue == nil)
        let inactive = ConfigurationListenPortPresentation(configuration: nil, observed: nil, active: false)
        #expect(inactive.value == "尚未确认")
    }
}
