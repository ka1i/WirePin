import Foundation
import Security
import Testing
import WirePinCore
@testable import WirePin

/// Opt-in only: build the test host with a fresh .InstallProbe-UUID bundle suffix.
/// Normal Debug/Release tests never request administrator authorization.
@Suite(.enabled(if: Bundle.main.bundleIdentifier?.hasPrefix("com.ixayda.WirePin.InstallProbe-") == true))
@MainActor
struct HelperInstallationIntegrationTests {
    @Test func installsImportsMaintainsAndCleansIsolatedService() async throws {
        let prepared = try HelperInstaller.prepare()
        let request = prepared.request
        let installation = request.installation
        try #require(installation.appIdentifier.hasPrefix("com.ixayda.WirePin.InstallProbe-"))
        for path in [installation.helperPath, installation.daemonPath, installation.bindingDirectoryPath] {
            var info = stat()
            try #require(lstat(path, &info) != 0 && errno == ENOENT, "Probe namespace must start empty")
        }
        let installationScript = try HelperInstallBootstrap.script(helperURL: prepared.helper, request: request)
        var attempted = false
        defer {
            let paths = [installation.helperPath, installation.daemonPath, installation.bindingDirectoryPath]
            if attempted && paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
                do { try cleanup(prepared.helper, request) }
                catch { Issue.record("Probe cleanup failed: \(error)") }
            }
        }
        attempted = true
        let output = try HelperInstallBootstrap.authorize(installationScript)
        let receipt = try HelperInstallBootstrap.decodeReceipt(output, requestID: request.requestID)
        try #require(receipt.outcome == .installed)

        let client = try HelperHealthClient(expectedHelper: request.helper, serviceName: installation.serviceLabel)
        let response = try await client.checkHealth()
        #expect(response.sequence > 0)
        await client.close()

        let duplicate = try HelperInstallBootstrap.authorize(installationScript)
        #expect(try HelperInstallBootstrap.decodeReceipt(duplicate, requestID: request.requestID).outcome == .occupied)

        let wrongHelper = try ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: String(repeating: "0", count: 40))
        let untrusted = try HelperHealthClient(expectedHelper: wrongHelper, serviceName: installation.serviceLabel)
        do {
            _ = try await untrusted.checkHealth()
            Issue.record("An untrusted helper identity must never return accepted health")
        } catch { }
        await untrusted.close()

        // Send an unsupported major version on an otherwise authenticated connection.
        let data = Data("{\"version\":{\"major\":2,\"minor\":0},\"requestID\":\"\(UUID().uuidString)\",\"action\":\"health\"}".utf8)
        let reply = try await rawHealth(data, service: installation.serviceLabel, expected: request.helper)
        let decoded = try HealthCodec.decodeReply(reply)
        #expect(decoded.outcome == .failure(.unsupportedVersion))

        let configurations = try HelperConfigurationClient(expectedHelper: request.helper, serviceName: installation.serviceLabel)
        #expect(try await configurations.list().configurations.isEmpty)
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\nAddress = 10.0.0.2/24\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\nAllowedIPs = 0.0.0.0/0\n".utf8)
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("WirePin-Import-" + UUID().uuidString + ".conf")
        try source.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let model = ConfigurationWorkspaceModel(readFile: { try ConfigurationImportFile.read($0) }, list: { try await configurations.list() }, importConfiguration: { try await configurations.importConfiguration($0, name: $1, displayName: $2) })
        await model.importFile(input)
        #expect(model.needsName)
        await model.confirmName("wg0")
        #expect(model.importState == .imported(try InterfaceName("wg0")))
        #expect(model.configurations.count == 1)
        #expect(model.configurations.first?.revision == ConfigurationRevision.digest(source))
        await #expect(throws: ConfigurationClientError.rejected(.nameConflict)) {
            try await configurations.importConfiguration(source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("wg0"))
        }
        await #expect(throws: ConfigurationClientError.rejected(.invalidConfiguration)) {
            try await configurations.importConfiguration(Data("invalid".utf8), name: InterfaceName("bad"), displayName: ConfigurationDisplayName("bad"))
        }
        #expect(try await configurations.list().configurations.count == 1)

        for operation in [HelperMaintenanceOperation.inspect, .restart, .repair] {
            let result = try maintain(operation, helper: prepared.helper, authorization: request)
            try #require(result.outcome == .completed)
            #expect(result.report?.installation == .installed)
            let probe = try HelperHealthClient(expectedHelper: request.helper, serviceName: installation.serviceLabel)
            _ = try await probe.checkHealth()
            await probe.close()
        }
        let removed = try maintain(.uninstall, helper: prepared.helper, authorization: request)
        try #require(removed.outcome == .completed)
        #expect(removed.report?.installation == .absent)
        #expect(removed.report?.registration == .absent)
        let reinstalled = try HelperInstallBootstrap.authorize(installationScript)
        try #require(try HelperInstallBootstrap.decodeReceipt(reinstalled, requestID: request.requestID).outcome == .installed)
        let restored = try HelperConfigurationClient(expectedHelper: request.helper, serviceName: installation.serviceLabel)
        let retained = try await restored.list()
        #expect(retained.configurations.map(\.interfaceName.value) == ["wg0"])
        #expect(retained.configurations.first?.displayName.value == input.deletingPathExtension().lastPathComponent)

    }

    private func maintain(_ operation: HelperMaintenanceOperation, helper: URL, authorization: FirstInstallRequest) throws -> HelperMaintenanceReceipt {
        let request = HelperMaintenanceRequest(operation: operation, authorization: authorization)
        let source = try HelperInstallBootstrap.script(helperURL: helper, maintenance: request)
        return try HelperInstallBootstrap.decodeMaintenanceReceipt(HelperInstallBootstrap.authorize(source), request: request)
    }

    private func cleanup(_ helper: URL, _ request: FirstInstallRequest) throws {
        let installation = request.installation
        try #require(installation.appIdentifier.hasPrefix("com.ixayda.WirePin.InstallProbe-"))
        let result = try maintain(.uninstall, helper: helper, authorization: request)
        try #require(result.outcome == .completed)
        let quote = HelperInstallBootstrap.shellQuote
        // This namespace was absent before the test; its records and journals all belong to this run.
        let commands = """
        set -eu
        /bin/rm -rf -- \(quote(installation.bindingDirectoryPath))
        """
        let escaped = commands.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        _ = try HelperInstallBootstrap.authorize("do shell script \"\(escaped)\" with administrator privileges")
    }

    private func rawHealth(_ data: Data, service: String, expected: ExactCodeIdentity) async throws -> Data {
        let connection = NSXPCConnection(machServiceName: service, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperXPCProtocol.self)
        connection.setCodeSigningRequirement(try expected.requirementString())
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(1))
        connection.invalidationHandler = { continuation.finish() }
        connection.interruptionHandler = { continuation.finish() }
        connection.activate()
        defer { connection.invalidate(); continuation.finish() }
        let timeout = Task { @concurrent in
            try await Task.sleep(for: .seconds(10))
            continuation.finish()
        }
        defer { timeout.cancel() }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in continuation.finish() }) as? any HelperXPCProtocol else {
            throw HelperClientError.transportFailure
        }
        proxy.health(data) { reply in continuation.yield(reply); continuation.finish() }
        for await value in stream { return value }
        throw HelperClientError.timedOut
    }
}
