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
        case loadingConfigurations
        case empty
        case interfaces(Notice?)
    }

    let content: Content

    init(helperStatus: HelperServiceStatus, listState: ConfigurationWorkspaceModel.ListState,
         configurationCount: Int,
         listError: String? = nil) {
        switch helperStatus {
        case .unchecked, .checking:
            content = .checking
        case .notInstalled, .needsRepair, .unreachable, .verificationFailed, .unconfirmed:
            content = .notice(Notice(title: helperStatus.headline, detail: helperStatus.detail, tone: helperStatus.tone))
        case .responding:
            let notice: Notice?
            if let listError, listState == .unavailable {
                notice = Notice(title: "接口列表未更新", detail: listError)
            } else {
                notice = nil
            }
            if configurationCount > 0 {
                content = .interfaces(notice)
            } else if let notice {
                content = .notice(notice)
            } else {
                switch listState {
                case .idle, .loading: content = .loadingConfigurations
                case .loaded: content = .empty
                case .unavailable: content = .notice(Notice(title: "无法载入本机配置", detail: listError))
                }
            }
        }
    }
}
