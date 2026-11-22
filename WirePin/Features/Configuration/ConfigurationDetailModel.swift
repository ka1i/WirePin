import Foundation
import Observation
import WirePinCore

struct ConfigurationDetailRequest: Equatable, Hashable {
    let interfaceName: InterfaceName
    let revision: String
    let refreshGeneration: UInt64
}

@MainActor @Observable
final class ConfigurationDetailModel {
    private(set) var snapshot: ConfigurationDetails?
    private(set) var feedback: StatusMessage?
    var error: String? { feedback?.text }
    @ObservationIgnored private let fetch: @Sendable (InterfaceName) async throws -> ConfigurationDetails
    @ObservationIgnored private var requestToken: UUID?

    init(fetch: @escaping @Sendable (InterfaceName) async throws -> ConfigurationDetails) { self.fetch = fetch }

    func load(_ request: ConfigurationDetailRequest) async {
        let token = UUID()
        requestToken = token
        snapshot = nil
        feedback = nil
        do {
            let value = try await fetch(request.interfaceName)
            try Task.checkCancellation()
            guard requestToken == token else { return }
            guard value.configuration.interfaceName == request.interfaceName else { throw HelperClientError.invalidReply }
            snapshot = value
        } catch {
            guard !Task.isCancelled, requestToken == token else { return }
            feedback = StatusMessage("配置详情无法读取，请重新载入。", tone: ConfigurationWorkspaceModel.feedback(for: error).tone)
        }
    }
}
