import Foundation

/// Authenticated helper operations. Implementations invoke the reply at most once per call.
@objc public protocol HelperXPCProtocol {
    func configuration(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    func health(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    func logs(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    func tunnel(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
