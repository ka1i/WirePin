import Testing
@testable import WirePinHelper

struct HelperReplySequenceTests {
    @Test func replySequenceExhaustionThrowsInsteadOfWrapping() throws {
        #expect(throws: HelperReplySequence.Failure.exhausted) { try HelperReplySequence.successor(of: .max) }
        #expect(try HelperReplySequence.successor(of: .max - 1) == .max)
    }
}
