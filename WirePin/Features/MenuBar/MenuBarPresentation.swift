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

    static func allowedAddresses(for snapshot: TunnelSnapshot, statistics: TunnelStatistics?,
                                 unavailable: Bool, at date: Date) -> String? {
        guard !unavailable, summary(for: snapshot).state == .active, snapshot.operationID == nil,
              let active = snapshot.active, let statistics, statistics.name == active.name,
              statistics.sampledAt >= active.startedAt,
              (0...10).contains(date.timeIntervalSince(statistics.sampledAt)),
              statistics.peers.allSatisfy({ $0.allowedIPs != nil }) else { return nil }
        let addresses = statistics.peers.flatMap { $0.allowedIPs ?? [] }
        return addresses.isEmpty ? "未设置" : addresses.prefix(2).joined(separator: "、") + (addresses.count > 2 ? "…" : "")
    }

    static func summary(for snapshot: TunnelSnapshot) -> (state: TunnelState, subject: InterfaceName?) {
        let state = snapshot.state == .failed && snapshot.active != nil ? TunnelState.active : snapshot.state
        let subject: InterfaceName?
        switch state {
        case .inactive: subject = nil
        case .connecting, .switching: subject = snapshot.target ?? snapshot.active?.name
        default: subject = snapshot.active?.name ?? snapshot.target
        }
        return (state, subject)
    }

    init(helperStatus: HelperServiceStatus, listState: ConfigurationWorkspaceModel.ListState,
         configurationCount: Int, unavailableConfigurations: [UnavailableConfiguration] = [],
         listError: String? = nil, feedback: StatusMessage?) {
        switch helperStatus {
        case .unchecked, .checking:
            content = .checking
        case .notInstalled, .needsRepair, .unreachable, .verificationFailed, .unconfirmed:
            content = .notice(Notice(title: helperStatus.headline, detail: helperStatus.detail, tone: helperStatus.tone))
        case .responding:
            let notice: Notice?
            if let feedback, !feedback.text.isEmpty {
                notice = Notice(title: feedback.tone == .error ? "接口操作未完成" : "隧道状态提示",
                                detail: feedback.text, tone: feedback.tone)
            } else if let listError, listState == .unavailable {
                notice = Notice(title: "接口列表未更新", detail: listError)
            } else if let unavailable = unavailableConfigurations.first {
                let reason = unavailable.failure == .invalidConfiguration ? "配置内容或接口名称无效" : "无法读取配置文件"
                let additional = unavailableConfigurations.count > 1 ? "，另有 \(unavailableConfigurations.count - 1) 个配置不可用" : ""
                notice = Notice(title: "部分配置不可用", detail: "\(unavailable.fileName)：\(reason)\(additional)。请在接口页面检查。",
                                tone: unavailable.failure == .invalidConfiguration ? .error : .warning)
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
