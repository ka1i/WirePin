import Foundation
import WirePinCore

struct MenuBarPresentation: Equatable {
    struct Notice: Equatable {
        let title: String
        var detail: String?
        var tone: StatusTone = .warning
    }

    enum Content: Equatable {
        case checking
        case notice(Notice)
        case ready
    }

    let content: Content

    init(helperStatus: HelperServiceStatus) {
        switch helperStatus {
        case .unchecked, .checking:
            content = .checking
        case .notInstalled, .needsRepair, .unreachable, .verificationFailed, .unconfirmed:
            content = .notice(Notice(title: helperStatus.headline, detail: helperStatus.detail, tone: helperStatus.tone))
        case .responding:
            content = .ready
        }
    }
}
