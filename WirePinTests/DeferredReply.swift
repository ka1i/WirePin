struct DeferredReply<Value: Sendable>: Sendable {
    let requests: AsyncStream<CheckedContinuation<Value, any Error>>
    private let continuation: AsyncStream<CheckedContinuation<Value, any Error>>.Continuation

    init() { (requests, continuation) = AsyncStream.makeStream() }

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation.yield($0) }
    }
}
