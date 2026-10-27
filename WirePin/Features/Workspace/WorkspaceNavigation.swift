enum WorkspaceSelection: Hashable {
    case logs
    case service
    case about

    var title: String {
        switch self {
        case .logs: "日志"
        case .service: "设置"
        case .about: "关于"
        }
    }
}
