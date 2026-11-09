import Darwin
import Foundation
import Synchronization
import XCTest
import WirePinCore
@testable import WirePinHelper

final class HelperRuntimeTests: XCTestCase {
    func testMalformedInstallAndServeArgumentsNeverReadTrustOrInstall() throws {
        let environment = try RuntimeEnvironment()
        for arguments in [["helper", "--maintain", "!base64"], ["helper", "--maintain", Data("{}".utf8).base64EncodedString()], ["helper", "--install"], ["helper", "--install", "!base64"],
                          ["helper", "--install", Data("{}".utf8).base64EncodedString()],
                          ["helper", "--serve", "com.ixayda.WirePin.Helper"],
                          ["helper", "--serve", "com.ixayda.WirePin", "extra"]] {
            XCTAssertEqual(HelperRuntime.run(arguments: arguments, environment: environment.value), EX_USAGE)
        }
        XCTAssertEqual(environment.observations.events.withLock { $0 }, [])
    }

    func testInstallPrintsOneCorrelatedReceiptAndNonrootRejectsWithoutInstalling() throws {
        let fixture = try InstallFixture()
        let captured = Mutex<[Data]>([])
        let attempts = Mutex(0)
        for uid: UInt32 in [0, 501] {
            let base = try RuntimeEnvironment(uid: uid).value
            let environment = HelperRuntime.Environment(effectiveUID: base.effectiveUID, loadBinding: base.loadBinding,
                validateSelf: base.validateSelf, bootSessionID: base.bootSessionID, now: base.now, serve: base.serve,
                install: { request in attempts.withLock { $0 += 1 }; return FirstInstallReceipt(requestID: request.requestID, outcome: .occupied) },
                writeReceipt: { data in captured.withLock { $0.append(data) } })
            XCTAssertEqual(HelperRuntime.run(arguments: ["helper", "--install", try JSONEncoder().encode(fixture.request).base64EncodedString()], environment: environment), EX_OK)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        let receipts = try captured.withLock { try $0.map { try JSONDecoder().decode(FirstInstallReceipt.self, from: $0) } }
        XCTAssertEqual(receipts.map(\.requestID), [fixture.request.requestID, fixture.request.requestID])
        XCTAssertEqual(receipts.map(\.outcome), [.occupied, .rejected])
    }

    func testMaintenancePrintsCorrelatedReceiptAndRequiresRoot() throws {
        let fixture = try InstallFixture()
        let captured = Mutex<[Data]>([])
        let attempts = Mutex(0)
        let request = HelperMaintenanceRequest(operation: .inspect, authorization: fixture.request)
        for uid: UInt32 in [0, 501] {
            let base = try RuntimeEnvironment(uid: uid).value
            let environment = HelperRuntime.Environment(effectiveUID: base.effectiveUID, loadBinding: base.loadBinding,
                validateSelf: base.validateSelf, bootSessionID: base.bootSessionID, now: base.now, serve: base.serve,
                maintain: { input in
                    attempts.withLock { $0 += 1 }
                    return HelperMaintenanceReceipt(requestID: input.authorization.requestID, operation: input.operation, outcome: .completed)
                }, writeReceipt: { data in captured.withLock { $0.append(data) } })
            XCTAssertEqual(HelperRuntime.run(arguments: ["helper", "--maintain", try HelperMaintenanceCodec.encodeRequest(request).base64EncodedString()], environment: environment), EX_OK)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        let receipts = try captured.withLock { try $0.map { try HelperMaintenanceCodec.decodeReceipt($0) } }
        XCTAssertEqual(receipts.map(\.requestID), [fixture.request.requestID, fixture.request.requestID])
        XCTAssertEqual(receipts.map(\.outcome), [.completed, .rejected])
    }

    func testServeRejectsDifferentBindingNamespaceBeforeServing() throws {
        let environment = try RuntimeEnvironment()
        XCTAssertEqual(HelperRuntime.run(arguments: ["helper", "--serve", "com.ixayda.WirePin.test"], environment: environment.value), EX_CONFIG)
        XCTAssertEqual(environment.observations.events.withLock { $0 }, ["load"])
    }
    func testOrdinaryArgumentsAreRejectedBeforeReadingTrust() throws {
        let environment = try RuntimeEnvironment()
        XCTAssertEqual(HelperRuntime.run(arguments: ["helper", "--health"], environment: environment.value), EX_USAGE)
        XCTAssertEqual(environment.observations.events.withLock { $0 }, [])
    }

    func testNonRootIsRejectedBeforeReadingTrust() throws {
        let environment = try RuntimeEnvironment(uid: 501)
        XCTAssertEqual(HelperRuntime.run(arguments: ["helper"], environment: environment.value), EX_NOPERM)
        XCTAssertEqual(environment.observations.events.withLock { $0 }, [])
    }

    func testStartupValidatesSelfAndBootBeforeServing() throws {
        let environment = try RuntimeEnvironment()
        XCTAssertEqual(HelperRuntime.run(arguments: ["helper"], environment: environment.value), EX_OK)
        XCTAssertEqual(environment.observations.events.withLock { $0 }, ["load", "self", "boot", "serve"])
    }

    func testSelfMismatchPreventsListenerCreation() throws {
        let environment = try RuntimeEnvironment(rejectSelf: true)
        XCTAssertEqual(HelperRuntime.run(arguments: ["helper"], environment: environment.value), EX_CONFIG)
        XCTAssertEqual(environment.observations.events.withLock { $0 }, ["load", "self"])
    }

    func testActualBootAndContinuousTimeAdaptersProduceValidValues() throws {
        let environment = HelperRuntime.Environment.live
        XCTAssertNotEqual(try environment.bootSessionID(), UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)))
        let first = try environment.now()
        XCTAssertGreaterThan(first, 0)
        XCTAssertGreaterThanOrEqual(try environment.now(), first)
    }
}

private final class RuntimeEnvironment: Sendable {
    let observations = RuntimeObservations()
    let value: HelperRuntime.Environment

    init(uid: UInt32 = 0, rejectSelf: Bool = false) throws {
        let binding = try HelperTrustBinding.decode(from: bindingJSON())
        let observations = self.observations
        value = HelperRuntime.Environment(effectiveUID: { uid }, loadBinding: {
            observations.events.withLock { $0.append("load") }; return binding
        }, validateSelf: { _ in
            observations.events.withLock { $0.append("self") }
            if rejectSelf { throw HelperTrustError.codeIdentity }
        }, bootSessionID: {
            observations.events.withLock { $0.append("boot") }; return UUID()
        }, now: { 100 }, serve: { _, _, _, _ in observations.events.withLock { $0.append("serve") } })
    }
}

private final class RuntimeObservations: Sendable { let events = Mutex<[String]>([]) }
