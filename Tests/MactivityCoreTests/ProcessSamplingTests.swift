import XCTest
@testable import MactivityCore

final class ProcessListParserTests: XCTestCase {
    func testParsesMacOSCPUTimeFormats() throws {
        XCTAssertEqual(try XCTUnwrap(ProcessListParser.parseCPUTime("0:01.25")), 1.25, accuracy: 1e-9)
        // macOS lets the minutes column run past 59.
        XCTAssertEqual(try XCTUnwrap(ProcessListParser.parseCPUTime("482:46.62")), 482 * 60 + 46.62, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ProcessListParser.parseCPUTime("1:02:03")), 3723, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ProcessListParser.parseCPUTime("2-01:02:03")), 2 * 86_400 + 3723, accuracy: 1e-9)
    }

    func testRejectsMalformedCPUTime() {
        for bad in ["", "abc", "1:2:3:4", "1:-2", "x-1:00"] {
            XCTAssertNil(ProcessListParser.parseCPUTime(bad), "expected \"\(bad)\" to be rejected")
        }
    }

    func testParsesPsOutputIncludingPathsWithSpaces() {
        let output = """
            0   12:34.56  51200 kernel_task
          341   60:05.54   8384 /usr/libexec/configd
        45394  482:46.62 412000 /Applications/Spotify.app/Contents/Frameworks/Spotify Helper (Renderer).app/Contents/MacOS/Spotify Helper (Renderer)
        garbage line
        """
        let records = ProcessListParser.parse(output)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records[0].command, "kernel_task")
        XCTAssertEqual(records[1].pid, 341)
        XCTAssertEqual(records[1].residentKilobytes, 8384)
        XCTAssertEqual(records[2].command,
                       "/Applications/Spotify.app/Contents/Frameworks/Spotify Helper (Renderer).app/Contents/MacOS/Spotify Helper (Renderer)")
    }

    func testDisplayNameIsTheLastPathComponent() {
        XCTAssertEqual(ProcessListParser.displayName(for: "/usr/libexec/configd"), "configd")
        XCTAssertEqual(ProcessListParser.displayName(for: "kernel_task"), "kernel_task")
        XCTAssertEqual(ProcessListParser.displayName(for: "/weird/"), "/weird/")
    }
}

final class ProcessCPUTrackerTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    private func record(_ pid: Int32, _ cpuSeconds: Double, command: String = "/bin/test") -> ProcessRecord {
        ProcessRecord(pid: pid, cpuSeconds: cpuSeconds, residentKilobytes: 2048, command: command)
    }

    func testFirstSampleHasNoCPUReading() {
        var tracker = ProcessCPUTracker()
        let usages = tracker.update(with: [record(1, 100)], at: 0)
        XCTAssertNil(usages[0].cpu)
        XCTAssertEqual(usages[0].memoryMegabytes, 2)
    }

    func testCPUIsTheShareOfTheIntervalSpentRunning() throws {
        var tracker = ProcessCPUTracker()
        _ = tracker.update(with: [record(1, 100), record(2, 50)], at: 0)
        // Over four seconds: pid 1 used one second, pid 2 used eight (two
        // cores flat out).
        let usages = tracker.update(with: [record(1, 101), record(2, 58)], at: 4 * second)
        XCTAssertEqual(try XCTUnwrap(usages[0].cpu), 25, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(usages[1].cpu), 200, accuracy: 1e-9)
    }

    func testIdleProcessThatWasBusyLongAgoReadsZero() throws {
        // The reason for the tracker: ps's pcpu would still report this one.
        var tracker = ProcessCPUTracker()
        _ = tracker.update(with: [record(1, 9_000)], at: 0)
        let usages = tracker.update(with: [record(1, 9_000)], at: 4 * second)
        XCTAssertEqual(try XCTUnwrap(usages[0].cpu), 0, accuracy: 1e-9)
    }

    func testRecycledPidStartsWithoutHistory() {
        var tracker = ProcessCPUTracker()
        _ = tracker.update(with: [record(7, 500)], at: 0)
        let usages = tracker.update(with: [record(7, 2)], at: 4 * second)
        XCTAssertNil(usages[0].cpu)
    }

    func testNewProcessHasNoReadingUntilSeenTwice() {
        var tracker = ProcessCPUTracker()
        _ = tracker.update(with: [record(1, 1)], at: 0)
        let usages = tracker.update(with: [record(1, 2), record(2, 5)], at: 4 * second)
        XCTAssertNotNil(usages[0].cpu)
        XCTAssertNil(usages[1].cpu)
    }

    func testSleepGapResetsInsteadOfAveragingOverTheNight() {
        var tracker = ProcessCPUTracker(maximumGap: 15)
        _ = tracker.update(with: [record(1, 1)], at: 0)
        let usages = tracker.update(with: [record(1, 30)], at: 3600 * second)
        XCTAssertNil(usages[0].cpu)
    }

    func testKernelProcessesHaveNoPath() {
        var tracker = ProcessCPUTracker()
        let usages = tracker.update(with: [record(0, 1, command: "kernel_task")], at: 0)
        XCTAssertNil(usages[0].path)
        XCTAssertNil(usages[0].revealPath)
    }
}

final class ProcessUsageTests: XCTestCase {
    private func usage(_ pid: Int32, _ name: String, cpu: Double?, memory: Double, path: String? = nil) -> ProcessUsage {
        ProcessUsage(pid: pid, name: name, path: path, cpu: cpu, memoryMegabytes: memory)
    }

    func testRevealPathSelectsTheOutermostAppBundle() {
        let helper = usage(1, "Helper", cpu: nil, memory: 1,
                           path: "/Applications/Spotify.app/Contents/Frameworks/Spotify Helper.app/Contents/MacOS/Spotify Helper")
        XCTAssertEqual(helper.revealPath, "/Applications/Spotify.app")
        let tool = usage(2, "configd", cpu: nil, memory: 1, path: "/usr/libexec/configd")
        XCTAssertEqual(tool.revealPath, "/usr/libexec/configd")
    }

    func testRankingByCPUPutsUnknownLastAndBreaksTiesByPid() {
        let ranked = ProcessRanking.byCPU([
            usage(5, "a", cpu: nil, memory: 1),
            usage(3, "b", cpu: 10, memory: 1),
            usage(2, "c", cpu: 50, memory: 1),
            usage(1, "d", cpu: 10, memory: 1),
        ])
        XCTAssertEqual(ranked.map(\.pid), [2, 1, 3, 5])
    }

    func testRankingByMemory() {
        let ranked = ProcessRanking.byMemory([
            usage(1, "a", cpu: nil, memory: 10),
            usage(2, "b", cpu: nil, memory: 900),
            usage(3, "c", cpu: nil, memory: 50),
        ])
        XCTAssertEqual(ranked.map(\.pid), [2, 3, 1])
    }

    func testFilterMatchesNameCaseInsensitivelyOrPid() {
        let all = [usage(1, "Safari", cpu: nil, memory: 1),
                   usage(42, "WindowServer", cpu: nil, memory: 1),
                   usage(7, "safaribookmarksyncagent", cpu: nil, memory: 1)]
        XCTAssertEqual(ProcessRanking.filter(all, matching: "SAFARI").map(\.pid), [1, 7])
        XCTAssertEqual(ProcessRanking.filter(all, matching: "42").map(\.pid), [42])
        XCTAssertEqual(ProcessRanking.filter(all, matching: "  ").count, 3)
        XCTAssertTrue(ProcessRanking.filter(all, matching: "zzz").isEmpty)
    }
}
