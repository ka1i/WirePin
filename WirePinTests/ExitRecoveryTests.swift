import Foundation
import Testing
@testable import WirePin

@MainActor
struct ExitRecoveryTests {
    @Test func pendingExitIsRecordedBeforeCleanupAndOnlyConfirmedCompletionClearsIt() throws {
        let suite = "WirePin.exit-tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let marker = URL.temporaryDirectory.appending(path: suite + "/exit.pending")
        defer { try? FileManager.default.removeItem(at: marker.deletingLastPathComponent()) }
        let recovery = ExitRecovery(markerURL: marker, defaults: defaults)
        let first = try recovery.begin()
        #expect(recovery.hasUnconfirmedExit)
        #expect(ExitRecovery(markerURL: marker, defaults: defaults).hasUnconfirmedExit)
        #expect(recovery.finish(first, confirmed: false))
        #expect(recovery.hasUnconfirmedExit)
        let second = try recovery.begin()
        #expect(!recovery.finish(first, confirmed: true))
        #expect(recovery.hasUnconfirmedExit)
        #expect(recovery.finish(second, confirmed: true))
        #expect(!recovery.hasUnconfirmedExit)
    }
    @Test func failedMarkerWriteDoesNotStartAnExit() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let recovery = ExitRecovery(markerURL: file.appending(path: "exit.pending"))
        #expect(throws: (any Error).self) { try recovery.begin() }
        #expect(recovery.pending == nil)
    }

    @Test func setupPromptIsOfferedOnlyOnceAndNeverForAnExistingHelper() throws {
        let suite = "WirePin.setup-tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HelperSetupPolicy.shouldOfferSetup(helperPresent: false, defaults: defaults))
        #expect(!HelperSetupPolicy.shouldOfferSetup(helperPresent: false, defaults: defaults))
        defaults.removePersistentDomain(forName: suite)
        #expect(!HelperSetupPolicy.shouldOfferSetup(helperPresent: true, defaults: defaults))
        #expect(!HelperSetupPolicy.shouldOfferSetup(helperPresent: false, defaults: defaults))
    }
}
