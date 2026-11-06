import WirePinCore

enum HelperServiceStatus: Equatable {
    case unchecked, checking, notInstalled, needsRepair, responding
    case unreachable(HelperHealthClientError)
    case verificationFailed(HelperHealthClientError)
    case unconfirmed(HelperHealthClientError)

    init(health: HelperHealthModel.State, installation: HelperInstallationPresence) {
        switch health {
        case .unchecked: self = .unchecked
        case .checking: self = .checking
        case .responding: self = .responding
        case .failed(let error):
            switch error {
            case .peerRejected, .invalidReply:
                self = .verificationFailed(error)
            case .remoteFailure(let failure):
                switch failure {
                case .deadlineExpired, .capacityExceeded:
                    self = .unconfirmed(error)
                case .invalidRequest, .unsupportedVersion, .unsupportedAction, .messageTooLarge,
                     .deadlineOutOfRange, .bootSessionMismatch, .requestIDConflict:
                    self = .verificationFailed(error)
                }
            case .clockFailure, .busy:
                self = .unconfirmed(error)
            default:
                switch installation {
                case .missing: self = .notInstalled
                case .residue: self = .needsRepair
                case .present, .unknown: self = .unreachable(error)
                }
            }
        }
    }

    var label: String {
        switch self {
        case .unchecked: "未检测"
        case .checking: "检测中"
        case .notInstalled: "未安装"
        case .needsRepair: "需修复"
        case .responding: "已响应"
        case .unreachable: "无法连接"
        case .verificationFailed: "验证失败"
        case .unconfirmed: "无法验证"
        }
    }

    var headline: String {
        switch self {
        case .notInstalled: "尚未安装可信后端助手"
        case .needsRepair: "可信后端助手安装未完成"
        case .unreachable: "暂时无法连接可信后端助手"
        case .verificationFailed: "可信后端助手验证失败"
        case .unconfirmed: "暂时无法确认可信后端助手状态"
        case .unchecked, .checking, .responding: "可信后端助手"
        }
    }

    var detail: String {
        switch self {
        case .unchecked: "尚未检查可信后端助手。"
        case .checking: "正在验证助手身份并检查响应…"
        case .notInstalled: "请先安装可信后端助手，再使用接口。"
        case .needsRepair: "检测到安装残留，请重新安装可信后端助手。"
        case .responding: "助手身份验证通过，已正常响应健康检查。"
        case .unreachable(.timedOut): "助手响应超时，请重新检测。"
        case .unreachable: "暂时无法连接助手，请重新检测。"
        case .verificationFailed(.peerRejected): "助手身份与当前版本不符，无法建立可信连接。"
        case .verificationFailed: "助手协议或响应异常，请检查安装版本。"
        case .unconfirmed(.remoteFailure(.deadlineExpired)): "助手检测请求已过期，请重新检测。"
        case .unconfirmed(.remoteFailure(.capacityExceeded)): "助手暂时繁忙，请稍后重新检测。"
        case .unconfirmed(.clockFailure): "无法读取系统时钟，本次检测未完成。"
        case .unconfirmed: "助手检查暂未完成，请稍后重新检测。"
        }
    }

    var tone: StatusTone {
        switch self {
        case .unchecked: .neutral
        case .checking: .information
        case .responding: .success
        case .notInstalled, .needsRepair, .unreachable, .unconfirmed: .warning
        case .verificationFailed: .error
        }
    }
}
