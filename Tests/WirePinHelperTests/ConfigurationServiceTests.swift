import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePinHelper

@Suite(.serialized) struct ConfigurationServiceTests {
    @Test func mutationsRecordOutcomesOnceWithoutLoggingSource() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let boot = UUID()
        let recorded = Mutex<[LogEntry]>([])
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 },
            record: { event, name, action in
                recorded.withLock { $0.append(LogEntry(source: .helper, event: event, interface: name, action: action)) }
            })
        let name = try InterfaceName("wg0")
        let request = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .importConfiguration(name, fixture.source, displayName: try ConfigurationDisplayName("wg0")))
        let data = try ConfigurationCodec.encodeRequest(request)
        _ = try service.handle(data)
        _ = try service.handle(data)
        #expect(recorded.withLock { $0.map(\.event) } == [.configurationImported])
        let conflict = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: request.operation)
        _ = try service.handle(ConfigurationCodec.encodeRequest(conflict))
        #expect(recorded.withLock { $0.map(\.event) } == [.configurationImported, .operationFailed])
        #expect(recorded.withLock { $0.last?.action } == .importConfiguration)
        #expect(recorded.withLock { $0.last?.line.hasSuffix("导入配置失败 · wg0") } == true)
    }

    @Test func importedDisplayNameSurvivesAStoreReload() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let boot = UUID()
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 })
        let request = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .importConfiguration(try InterfaceName("hk01"), fixture.source, displayName: try ConfigurationDisplayName("hk01")))
        var object = try #require(JSONSerialization.jsonObject(with: ConfigurationCodec.encodeRequest(request)) as? [String: Any])
        var operation = try #require(object["operation"] as? [String: Any])
        operation["displayName"] = "香港节点"
        object["operation"] = operation
        guard case .imported = try ConfigurationCodec.decodeReply(service.handle(JSONSerialization.data(withJSONObject: object))).outcome else {
            Issue.record("Expected a successful import"); return
        }
        let records = try fixture.store().list().configurations
        let record = try #require(records.first)
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        #expect(encoded["displayName"] as? String == "香港节点")
        #expect(record.interfaceName.value == "hk01")
        #expect(try Data(contentsOf: fixture.file("hk01.conf")) == fixture.source)
    }

    @Test func importAndListUseSameStoreAndDuplicateRequestDoesNotWriteAgain() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let boot = UUID()
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 })
        let request = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .importConfiguration(try InterfaceName("wg0"), fixture.source, displayName: try ConfigurationDisplayName("wg0")))
        let data = try ConfigurationCodec.encodeRequest(request)
        let first = try service.handle(data)
        #expect(try service.handle(data) == first)
        guard case .imported = try ConfigurationCodec.decodeReply(first).outcome else { Issue.record("Expected imported result"); return }
        let list = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .list)
        guard case .listed(let snapshot) = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(list))).outcome else { Issue.record("Expected list"); return }
        #expect(snapshot.configurations.count == 1)
    }

    @Test func expiredAndUnauthorizedRequestsNeverPublish() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let boot = UUID()
        let time = Mutex<UInt64>(1)
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { time.withLock { $0 } })
        let request = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .importConfiguration(try InterfaceName("wg0"), fixture.source, displayName: try ConfigurationDisplayName("wg0")))
        time.withLock { $0 = 101 }
        #expect(try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request))).outcome == .failure(.deadlineExpired))
        time.withLock { $0 = 1 }
        #expect(try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request), authorize: { throw ConfigurationFailureCode.unauthorized })).outcome == .failure(.unauthorized))
        #expect(try fixture.store().list().configurations.isEmpty)
    }

    @Test func reusedRequestIDWithDifferentPayloadIsRejected() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let boot = UUID()
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 })
        let id = UUID()
        for name in ["one", "two"] {
            let request = ConfigurationRequest(requestID: id, deadline: try deadline(boot), operation: .importConfiguration(try InterfaceName(name), fixture.source, displayName: try ConfigurationDisplayName(name)))
            let outcome = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request))).outcome
            if name == "two" { #expect(outcome == .failure(.requestIDConflict)) }
        }
        #expect(try fixture.store().list().configurations.count == 1)
    }

    @Test func largeValidConfigurationsStillHaveAnEnumerableSummary() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let boot = UUID()
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 })
        let addresses = Array(repeating: "::", count: 80_000).joined(separator: ",")
        let source = Data(String(decoding: fixture.source, as: UTF8.self).replacingOccurrences(of: "Address = 10.0.0.2/24", with: "Address = " + addresses).utf8)
        for name in ["one", "two"] {
            let request = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .importConfiguration(try InterfaceName(name), source, displayName: try ConfigurationDisplayName(name)))
            guard case .imported = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request))).outcome else { Issue.record("Valid configuration did not import"); return }
        }
        let list = ConfigurationRequest(requestID: UUID(), deadline: try deadline(boot), operation: .list)
        guard case .listed(let snapshot) = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(list))).outcome else { Issue.record("Successful imports must remain enumerable"); return }
        #expect(snapshot.configurations.count == 2)
    }

    @Test(arguments: [false, true])
    func coldFullStoreCanBeListedWithinTheRequestDeadline(distinctPrefixes: Bool) throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        var base = fixture.source
        var count = 0
        while true {
            let line = distinctPrefixes ? "\nAllowedIPs=::\(String(count, radix: 16))/128" : "\nAllowedIPs=::/0"
            let data = Data(line.utf8)
            guard base.count + data.count + 16 <= ConfigurationParser.maximumBytes else { break }
            base.append(data)
            count += 1
        }
        _ = try fixture.store().importConfiguration(base, name: InterfaceName("wg0"))
        for index in 1..<ConfigurationLimits.maximumConfigurations {
            let file = fixture.file("wg\(index).conf")
            try (base + Data("\n# \(index)\n".utf8)).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        // A new store must handle existing files without a warm import or content cache.
        let boot = UUID()
        let now: @Sendable () throws -> UInt64 = { try SystemContinuousClock.continuousNanoseconds() }
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: now)
        let request = ConfigurationRequest(requestID: UUID(), deadline: try RequestDeadline.after(
            nanoseconds: HelperProtocolLimits.maximumRequestNanoseconds,
            from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: try now())), operation: .list)
        let reply = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request)))
        guard case .listed(let snapshot) = reply.outcome else { Issue.record("Cold list failed: \(reply.outcome)"); return }
        #expect(snapshot.configurations.count == ConfigurationLimits.maximumConfigurations)
        #expect(snapshot.unavailableCount == 0)
        #expect(Set(snapshot.configurations.map(\.revision)).count == ConfigurationLimits.maximumConfigurations)
    }

    private func deadline(_ boot: UUID) throws -> RequestDeadline {
        try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1))
    }
}
