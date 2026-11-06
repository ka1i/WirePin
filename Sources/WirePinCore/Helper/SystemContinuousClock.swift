import Darwin
import Foundation

/// Samples system boot identity and continuous nanoseconds, including time spent asleep.
public enum SystemContinuousClock {
    public enum Failure: Error, Equatable, Sendable { case unavailable }

    public static func bootSessionID() throws -> UUID {
        var bytes = [CChar](repeating: 0, count: 128)
        var count = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &count, nil, 0) == 0,
              count > 1, count <= bytes.count, bytes[count - 1] == 0,
              let identifier = UUID(uuidString: String(decoding: bytes.prefix(count - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)) else {
            throw Failure.unavailable
        }
        return identifier
    }

    public static func continuousNanoseconds() throws -> UInt64 {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS else { throw Failure.unavailable }
        return try ContinuousInstant.nanoseconds(ticks: mach_continuous_time(), numerator: timebase.numer, denominator: timebase.denom)
    }
}
