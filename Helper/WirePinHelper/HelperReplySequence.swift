enum HelperReplySequence {
    enum Failure: Error { case exhausted }

    static func successor(of previous: UInt64) throws -> UInt64 {
        let (next, overflow) = previous.addingReportingOverflow(1)
        guard !overflow else { throw Failure.exhausted }
        return next
    }
}
