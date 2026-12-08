import Foundation

/// Measures the real time between two polls of a cumulative counter, and
/// refuses to vouch for an interval that is too long to mean anything.
///
/// The counters behind every rate (bytes sent, bytes read, CPU seconds) are
/// running totals; a rate is their difference divided by the time between
/// samples. Assuming that time is the nominal one second breaks in exactly the
/// cases a monitor is looked at afterwards: across sleep the whole night's
/// traffic lands in one "second", and a timer delayed by a busy main thread
/// overstates whatever happened while it waited.
public struct SampleClock {
    /// The longest gap that still yields a reading. Beyond it the interval
    /// spans something the counters cannot describe — sleep, a stall — and the
    /// sample only re-establishes the baseline.
    public let maximumGap: TimeInterval
    private var lastTick: UInt64?

    public init(maximumGap: TimeInterval) {
        self.maximumGap = maximumGap
    }

    /// Records a sample taken at `nanoseconds` on a monotonic clock and returns
    /// the elapsed seconds since the previous one, or nil when there is no
    /// usable interval: the first sample, a clock that did not advance, or a
    /// gap longer than `maximumGap`.
    public mutating func lap(at nanoseconds: UInt64) -> TimeInterval? {
        defer { lastTick = nanoseconds }
        guard let previous = lastTick, nanoseconds > previous else { return nil }
        let elapsed = TimeInterval(nanoseconds - previous) / 1_000_000_000
        return elapsed <= maximumGap ? elapsed : nil
    }

    /// Forgets the previous sample, so the next one only sets a baseline.
    public mutating func reset() { lastTick = nil }

    /// Nanoseconds on a clock that keeps counting through sleep and ignores
    /// changes to the wall clock. Counting through sleep is the point: a
    /// clock that paused would make a sleep look like no gap at all.
    public static func now() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_MONOTONIC)
    }
}

public enum Rate {
    /// Converts a counter delta over `elapsed` seconds into a per-second
    /// figure, rounded to whole units.
    public static func perSecond(_ delta: UInt64, over elapsed: TimeInterval) -> UInt64 {
        guard elapsed > 0, elapsed.isFinite else { return 0 }
        let rate = Double(delta) / elapsed
        return rate >= Double(UInt64.max) ? .max : UInt64(rate.rounded())
    }

    /// The increase of a counter that may wrap at the width of `T`. Kernel
    /// interface counters are 32-bit, so a saturated gigabit link wraps one
    /// about every half minute; wrapping subtraction stays correct across a
    /// single wrap.
    public static func delta<T: FixedWidthInteger & UnsignedInteger>(from previous: T, to current: T) -> UInt64 {
        UInt64(current &- previous)
    }

    /// The increase of a 64-bit total that should only ever grow. A drop means
    /// a contributor vanished (a disk ejected between polls), not a wrap, so it
    /// reads as no activity rather than as an absurd figure.
    public static func monotonicDelta(from previous: UInt64, to current: UInt64) -> UInt64 {
        current >= previous ? current - previous : 0
    }
}
