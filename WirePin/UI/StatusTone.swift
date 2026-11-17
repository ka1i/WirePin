import SwiftUI
import WirePinCore

enum StatusTone: Equatable {
    case neutral, information, success, warning, error

    var color: Color {
        switch self {
        case .neutral: .secondary
        case .information: .blue
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }

    static func operationFailure(_ error: HelperClientError) -> Self {
        switch error {
        case .peerRejected, .remoteFailure: .error
        // A malformed reply cannot establish whether a mutation committed.
        case .invalidReply, .busy, .closed, .timedOut, .connectionInterrupted, .connectionInvalidated,
             .transportFailure, .clockFailure: .warning
        }
    }

    @MainActor
    static func tunnel(for state: TunnelState, observation: ApplicationModel.StatusObservation,
                       health: HelperHealthModel.State) -> Self {
        switch state {
        case .inactive: .neutral
        case .connecting, .disconnecting, .switching: .information
        case .active: .success
        case .failed: .error
        case .unknown:
            if case .failed = health { .warning }
            else if observation != .pending { .warning }
            else { .neutral }
        }
    }
}

struct StatusMessage: Equatable {
    let text: String
    let tone: StatusTone

    init(_ text: String, tone: StatusTone) {
        self.text = text
        self.tone = tone
    }
}
