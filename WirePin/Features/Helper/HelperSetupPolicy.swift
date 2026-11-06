// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum HelperSetupPolicy {
    private static let presentedKey = "com.ixayda.wirepin.helper-setup-presented"

    /// Remember presentation so skipping, dismissing or cancelling installation
    /// never causes another automatic prompt. Settings remain available.
    static func shouldOfferSetup(helperPresent: Bool, defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: presentedKey) else { return false }
        defaults.set(true, forKey: presentedKey)
        return !helperPresent
    }
}
