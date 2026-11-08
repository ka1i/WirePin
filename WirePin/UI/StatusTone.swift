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
}

struct StatusMessage: Equatable {
    let text: String
    let tone: StatusTone

    init(_ text: String, tone: StatusTone) {
        self.text = text
        self.tone = tone
    }
}
