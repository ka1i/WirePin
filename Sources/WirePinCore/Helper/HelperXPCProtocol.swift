import Foundation

/// The single supported helper action. Implementations invoke the reply at most once per call.
@objc public protocol HelperXPCProtocol {
    func health(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
