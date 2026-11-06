import Foundation
import Testing
@testable import WirePin

@MainActor
struct ExitRecoveryTests {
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
