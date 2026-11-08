enum WorkspaceSelection: Hashable {
    case interface(String)
    case logs
    case service
    case about

    var title: String {
        switch self {
        case .interface(let name): name
        case .logs: "日志"
        case .service: "设置"
        case .about: "关于"
        }
    }
}
