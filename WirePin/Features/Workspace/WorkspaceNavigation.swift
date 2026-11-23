enum WorkspaceSelection: Hashable {
    case interface(String)
    case logs
    case service
    case about

    static func reconciled(_ selection: Self?, available: [String]) -> Self? {
        switch selection {
        case .interface(let name) where !available.contains(name): available.first.map(Self.interface)
        case nil: available.first.map(Self.interface)
        default: selection
        }
    }

    var title: String {
        switch self {
        case .interface(let name): name
        case .logs: "日志"
        case .service: "设置"
        case .about: "关于"
        }
    }
}
