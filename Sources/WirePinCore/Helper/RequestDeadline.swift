import Foundation

/// A sample of the continuous clock, in nanoseconds since the identified boot (including sleep).
public struct ContinuousInstant: Equatable, Sendable {
    public let bootSessionID: UUID
    public let continuousNanoseconds: UInt64

    public init(bootSessionID: UUID, continuousNanoseconds: UInt64) {
        self.bootSessionID = bootSessionID
        self.continuousNanoseconds = continuousNanoseconds
    }

    /// Converts mach continuous ticks using its timebase without overflowing the intermediate product.
    public static func nanoseconds(ticks: UInt64, numerator: UInt32, denominator: UInt32) throws -> UInt64 {
        guard numerator != 0, denominator != 0 else { throw HelperProtocolError.deadlineOutOfRange }
        let product = ticks.multipliedFullWidth(by: UInt64(numerator))
        let divisor = UInt64(denominator)
        guard product.high < divisor else { throw HelperProtocolError.deadlineOutOfRange }
        return divisor.dividingFullWidth(product).quotient
    }
}

public struct RequestDeadline: Codable, Equatable, Sendable {
    public let bootSessionID: UUID
    public let continuousNanoseconds: UInt64

    public init(bootSessionID: UUID, continuousNanoseconds: UInt64) {
        self.bootSessionID = bootSessionID
        self.continuousNanoseconds = continuousNanoseconds
    }

    public static func after(nanoseconds: UInt64, from instant: ContinuousInstant) throws -> RequestDeadline {
        guard nanoseconds > 0, nanoseconds <= HelperProtocolLimits.maximumRequestNanoseconds else {
            throw HelperProtocolError.deadlineOutOfRange
        }
        let (value, overflow) = instant.continuousNanoseconds.addingReportingOverflow(nanoseconds)
        guard !overflow else { throw HelperProtocolError.deadlineOutOfRange }
        return RequestDeadline(bootSessionID: instant.bootSessionID, continuousNanoseconds: value)
    }

    public func validate(at instant: ContinuousInstant) throws {
        guard bootSessionID == instant.bootSessionID else { throw HelperProtocolError.bootSessionMismatch }
        guard continuousNanoseconds > instant.continuousNanoseconds else { throw HelperProtocolError.deadlineExpired }
        guard continuousNanoseconds - instant.continuousNanoseconds <= HelperProtocolLimits.maximumRequestNanoseconds else {
            throw HelperProtocolError.deadlineOutOfRange
        }
    }

    public func responseDeadline() throws -> RequestDeadline {
        let (value, overflow) = continuousNanoseconds.addingReportingOverflow(HelperProtocolLimits.responseAllowanceNanoseconds)
        guard !overflow else { throw HelperProtocolError.deadlineOutOfRange }
        return RequestDeadline(bootSessionID: bootSessionID, continuousNanoseconds: value)
    }
}
