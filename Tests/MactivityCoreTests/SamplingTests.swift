import XCTest
@testable import MactivityCore

final class SampleClockTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    func testFirstSampleOnlySetsTheBaseline() {
        var clock = SampleClock(maximumGap: 5)
        XCTAssertNil(clock.lap(at: 10 * second))
        XCTAssertEqual(clock.lap(at: 11 * second), 1)
    }

    func testReportsTheRealIntervalNotTheNominalOne() throws {
        var clock = SampleClock(maximumGap: 5)
        _ = clock.lap(at: 0)
        // A timer delayed by a busy main thread fires late.
        XCTAssertEqual(try XCTUnwrap(clock.lap(at: 2_500_000_000)), 2.5, accuracy: 1e-9)
    }

    func testAGapLongerThanTheMaximumYieldsNoReading() {
        var clock = SampleClock(maximumGap: 5)
        _ = clock.lap(at: 0)
        // Eight hours asleep.
        XCTAssertNil(clock.lap(at: 8 * 3600 * second))
        // ...and the sample after it is measured from the wake, not the sleep.
        XCTAssertEqual(clock.lap(at: 8 * 3600 * second + second), 1)
    }

    func testAClockThatDidNotAdvanceYieldsNoReading() {
        var clock = SampleClock(maximumGap: 5)
        _ = clock.lap(at: 5 * second)
        XCTAssertNil(clock.lap(at: 5 * second))
    }

    func testResetForgetsTheBaseline() {
        var clock = SampleClock(maximumGap: 5)
        _ = clock.lap(at: 0)
        clock.reset()
        XCTAssertNil(clock.lap(at: second))
    }

    func testNowIsMonotonic() {
        let first = SampleClock.now()
        let second = SampleClock.now()
        XCTAssertGreaterThanOrEqual(second, first)
    }
}

final class RateTests: XCTestCase {
    func testDividesByTheElapsedTime() {
        XCTAssertEqual(Rate.perSecond(10_000, over: 2), 5_000)
        XCTAssertEqual(Rate.perSecond(1_000, over: 0.5), 2_000)
    }

    func testNonsenseIntervalsGiveZero() {
        XCTAssertEqual(Rate.perSecond(1_000, over: 0), 0)
        XCTAssertEqual(Rate.perSecond(1_000, over: -1), 0)
        XCTAssertEqual(Rate.perSecond(1_000, over: .nan), 0)
    }

    func testThirtyTwoBitCounterWrapIsAnIncreaseNotADrop() {
        let before: UInt32 = .max - 99
        let after: UInt32 = 400
        XCTAssertEqual(Rate.delta(from: before, to: after), 500)
    }

    func testAShrinkingTotalReadsAsNoActivity() {
        XCTAssertEqual(Rate.monotonicDelta(from: 1_000, to: 400), 0)
        XCTAssertEqual(Rate.monotonicDelta(from: 400, to: 1_000), 600)
    }
}
