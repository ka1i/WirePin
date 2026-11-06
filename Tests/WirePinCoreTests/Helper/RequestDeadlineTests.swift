import Foundation
import Testing
@testable import WirePinCore

@Suite struct RequestDeadlineTests {
    let boot = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    @Test func checksExpirationBudgetAndBoot() throws {
        let now = ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 100)
        try RequestDeadline(bootSessionID: boot, continuousNanoseconds: 30_000_000_100).validate(at: now)
        #expect(throws: HelperProtocolError.deadlineExpired) {
            try RequestDeadline(bootSessionID: boot, continuousNanoseconds: 100).validate(at: now)
        }
        #expect(throws: HelperProtocolError.deadlineExpired) {
            try RequestDeadline(bootSessionID: boot, continuousNanoseconds: 99).validate(at: now)
        }
        #expect(throws: HelperProtocolError.deadlineOutOfRange) {
            try RequestDeadline(bootSessionID: boot, continuousNanoseconds: 30_000_000_101).validate(at: now)
        }
        #expect(throws: HelperProtocolError.bootSessionMismatch) {
            try RequestDeadline(bootSessionID: UUID(), continuousNanoseconds: 101).validate(at: now)
        }
    }
    @Test func deadlineConstructionUsesCheckedArithmetic() throws {
        let now = ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 100)
        #expect(try RequestDeadline.after(nanoseconds: 30_000_000_000, from: now).continuousNanoseconds == 30_000_000_100)
        for invalidBudget: UInt64 in [0, 30_000_000_001, .max] {
            #expect(throws: HelperProtocolError.deadlineOutOfRange) {
                try RequestDeadline.after(nanoseconds: invalidBudget, from: now)
            }
        }
        #expect(throws: HelperProtocolError.deadlineOutOfRange) {
            try RequestDeadline.after(nanoseconds: 1, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: .max))
        }
    }
    @Test func convertsContinuousTicksWithoutOverflowOrDivideByZero() throws {
        #expect(try ContinuousInstant.nanoseconds(ticks: 3, numerator: 125, denominator: 3) == 125)
        #expect(try ContinuousInstant.nanoseconds(ticks: .max, numerator: 2, denominator: 2) == .max)
        #expect(throws: HelperProtocolError.deadlineOutOfRange) {
            try ContinuousInstant.nanoseconds(ticks: .max, numerator: 2, denominator: 1)
        }
        #expect(throws: HelperProtocolError.deadlineOutOfRange) {
            try ContinuousInstant.nanoseconds(ticks: 1, numerator: 1, denominator: 0)
        }
    }
    @Test func responseDeadlineAddsFiveSecondAllowanceWithCheckedArithmetic() throws {
        let deadline = RequestDeadline(bootSessionID: boot, continuousNanoseconds: 100)
        #expect(try deadline.responseDeadline().continuousNanoseconds == 5_000_000_100)
        #expect(throws: HelperProtocolError.deadlineOutOfRange) {
            try RequestDeadline(bootSessionID: boot, continuousNanoseconds: .max).responseDeadline()
        }
    }
}
