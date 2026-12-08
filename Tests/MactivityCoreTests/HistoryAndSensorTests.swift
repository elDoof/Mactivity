import XCTest
@testable import MactivityCore

final class MetricHistoryTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000) // a whole minute

    private func fill(_ history: inout MetricHistory, seconds: Int, value: (Int) -> Double) {
        for second in 0..<seconds {
            history.append(value(second), at: origin.addingTimeInterval(TimeInterval(second)))
        }
    }

    func testMinuteRangeKeepsAboutSixtyOneSecondPoints() {
        var history = MetricHistory()
        fill(&history, seconds: 500) { Double($0) }
        let points = history.points(for: .minute)
        XCTAssertLessThanOrEqual(points.count, 62)
        XCTAssertEqual(points.last?.value, 499)
    }

    func testCoarseRangesAverageTheirBuckets() {
        var history = MetricHistory()
        // Ten seconds at 0, then ten at 100.
        fill(&history, seconds: 20) { $0 < 10 ? 0 : 100 }
        let points = history.points(for: .tenMinutes)
        XCTAssertEqual(points.map(\.value), [0, 100])
    }

    func testOpenBucketIsIncludedSoTheLineReachesThePresent() {
        var history = MetricHistory()
        fill(&history, seconds: 3) { _ in 40 }
        XCTAssertEqual(history.points(for: .hour).map(\.value), [40])
        XCTAssertEqual(history.latest?.value, 40)
    }

    func testHourRangeIsBoundedAfterLongUptime() {
        var history = MetricHistory()
        fill(&history, seconds: 3 * 3600) { _ in 1 }
        XCTAssertLessThanOrEqual(history.points(for: .hour).count, 62)
        XCTAssertLessThanOrEqual(history.points(for: .tenMinutes).count, 62)
    }

    func testNonFiniteValuesAreDropped() {
        var history = MetricHistory()
        history.append(.nan, at: origin)
        history.append(.infinity, at: origin)
        XCTAssertNil(history.latest)
        XCTAssertTrue(history.points(for: .minute).isEmpty)
    }

    func testLayoutPlacesPointsByTimeAndBreaksAcrossGaps() throws {
        var history = MetricHistory()
        fill(&history, seconds: 10) { _ in 5 }
        // The Mac sleeps for twenty seconds, then samples resume.
        for second in 30..<40 {
            history.append(7, at: origin.addingTimeInterval(TimeInterval(second)))
        }
        let runs = HistoryLayout.segments(of: history.points(for: .minute), in: .minute)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(try XCTUnwrap(runs.last?.last?.fraction), 1, accuracy: 1e-9)
        // The first run sits where it happened, 39 seconds before the end.
        XCTAssertEqual(try XCTUnwrap(runs.first?.first?.fraction), (60 - 39) / 60.0, accuracy: 1e-9)
    }

    func testLayoutDropsPointsOlderThanTheRange() {
        var history = MetricHistory()
        fill(&history, seconds: 61) { Double($0) }
        let runs = HistoryLayout.segments(of: history.points(for: .minute), in: .minute)
        let fractions = runs.flatMap { $0 }.map(\.fraction)
        XCTAssertTrue(fractions.allSatisfy { (0...1).contains($0) })
        XCTAssertEqual(fractions.count, 61)
    }
}

final class SMCValueTests: XCTestCase {
    func testDecodesAppleSiliconFloatFanSpeed() throws {
        // Bytes read from an M3 Pro's F0Ac key.
        let rpm = try XCTUnwrap(SMCValue.decode(type: "flt ", bytes: [92, 22, 17, 69]))
        XCTAssertEqual(rpm, 2321.4, accuracy: 0.01)
    }

    func testDecodesIntelFixedPointTypes() throws {
        // fpe2: 1200 RPM is 4800 = 0x12C0.
        XCTAssertEqual(SMCValue.decode(type: "fpe2", bytes: [0x12, 0xC0]), 1200)
        // sp78: 45.5 °C is 0x2D80.
        XCTAssertEqual(try XCTUnwrap(SMCValue.decode(type: "sp78", bytes: [0x2D, 0x80])), 45.5, accuracy: 1e-9)
        // sp78 is signed.
        XCTAssertEqual(try XCTUnwrap(SMCValue.decode(type: "sp78", bytes: [0xFF, 0x00])), -1, accuracy: 1e-9)
    }

    func testDecodesIntegersAndRejectsShortOrUnknown() {
        XCTAssertEqual(SMCValue.decode(type: "ui8 ", bytes: [2]), 2)
        XCTAssertEqual(SMCValue.decode(type: "ui16", bytes: [0x01, 0x00]), 256)
        XCTAssertEqual(SMCValue.decode(type: "ui32", bytes: [0, 0, 1, 0]), 256)
        XCTAssertNil(SMCValue.decode(type: "flt ", bytes: [1, 2]))
        XCTAssertNil(SMCValue.decode(type: "ch8*", bytes: [1, 2, 3, 4]))
    }

    func testFourCharCodesRoundTrip() {
        XCTAssertEqual(SMCValue.fourCharCode("FNum"), 0x464E_756D)
        XCTAssertEqual(SMCValue.string(fromFourCharCode: SMCValue.fourCharCode("F0Ac")), "F0Ac")
    }
}

final class SensorClassifierTests: XCTestCase {
    func testSummarisesAppleSiliconM3Sensors() throws {
        // Names and values as an M3 Pro reports them.
        let summary = SensorClassifier.summarize([
            ("PMU tdie1", 53.3), ("PMU tdie10", 55.3), ("PMU tdie2", 52.5),
            ("PMU tdev1", 46.1), ("PMU tcal", 51.9),
            ("NAND CH0 temp", 38.0),
            ("gas gauge battery", 30.9), ("gas gauge battery", 30.0),
        ])
        XCTAssertEqual(summary.cpu, 55.3)
        XCTAssertNil(summary.gpu)
        XCTAssertEqual(summary.ssd, 38.0)
        XCTAssertEqual(try XCTUnwrap(summary.battery), 30.45, accuracy: 1e-9)
    }

    func testRecognisesM1ClusterSensors() {
        let summary = SensorClassifier.summarize([
            ("pACC MTR Temp Sensor2", 61), ("eACC MTR Temp Sensor0", 48),
            ("GPU MTR Temp Sensor1", 44),
        ])
        XCTAssertEqual(summary.cpu, 61)
        XCTAssertEqual(summary.gpu, 44)
    }

    func testIgnoresDisconnectedSensorsAndUnknownNames() {
        let summary = SensorClassifier.summarize([
            ("PMU tdie1", 0), ("PMU tdie2", 200), ("Mystery sensor", 50),
        ])
        XCTAssertTrue(summary.isEmpty)
    }
}
