import Foundation

/// One line of `ps -axo pid=,cputime=,rss=,comm=`.
public struct ProcessRecord: Equatable {
    public let pid: Int32
    /// Total CPU time the process has used since it started, in seconds.
    public let cpuSeconds: Double
    public let residentKilobytes: Double
    /// The executable path as `ps` reports it. Kernel processes have a bare
    /// name here rather than a path.
    public let command: String

    public init(pid: Int32, cpuSeconds: Double, residentKilobytes: Double, command: String) {
        self.pid = pid
        self.cpuSeconds = cpuSeconds
        self.residentKilobytes = residentKilobytes
        self.command = command
    }
}

/// A process as the panel shows it.
public struct ProcessUsage: Identifiable, Equatable {
    public let pid: Int32
    public let name: String
    /// The executable path, or nil for kernel processes that have none.
    public let path: String?
    /// Current CPU load as a percentage of one core, so a busy multithreaded
    /// process can exceed 100 — the convention Activity Monitor and `top`
    /// share. Nil until the process has been seen twice.
    public let cpu: Double?
    public let memoryMegabytes: Double

    /// Keyed by pid, so a row keeps its identity from one sample to the next
    /// instead of every row being rebuilt every few seconds.
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, path: String?, cpu: Double?, memoryMegabytes: Double) {
        self.pid = pid
        self.name = name
        self.path = path
        self.cpu = cpu
        self.memoryMegabytes = memoryMegabytes
    }

    /// What Reveal in Finder should select: the enclosing app bundle for a
    /// process that lives inside one (helpers included — the outermost bundle
    /// is the thing the user recognises), otherwise the executable itself.
    public var revealPath: String? {
        guard let path else { return nil }
        if let range = path.range(of: ".app/") {
            return String(path[..<range.lowerBound]) + ".app"
        }
        return path
    }
}

public enum ProcessListParser {
    /// Arguments for `/bin/ps`. The trailing `=` on each column suppresses the
    /// header line. `comm` goes last because it may contain spaces.
    public static let psArguments = ["-axo", "pid=,cputime=,rss=,comm="]

    public static func parse(_ output: String) -> [ProcessRecord] {
        var records: [ProcessRecord] = []
        records.reserveCapacity(1024)
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4,
                  let pid = Int32(fields[0]),
                  let cpuSeconds = parseCPUTime(fields[1]),
                  let resident = Double(fields[2]) else { continue }
            let command = fields[3].trimmingCharacters(in: .whitespaces)
            guard !command.isEmpty else { continue }
            records.append(ProcessRecord(pid: pid, cpuSeconds: cpuSeconds,
                                         residentKilobytes: resident, command: command))
        }
        return records
    }

    /// Parses `ps` CPU time. macOS prints minutes and seconds ("482:46.62"),
    /// with minutes unbounded; other formats add hours ("1:02:03") and a day
    /// prefix ("2-01:02:03"). All of them read right to left as seconds,
    /// minutes, hours, so one parser covers every variant.
    public static func parseCPUTime<S: StringProtocol>(_ text: S) -> Double? {
        var days = 0.0
        var clock = Substring(text)
        if let dash = clock.firstIndex(of: "-") {
            guard let parsedDays = Double(clock[..<dash]) else { return nil }
            days = parsedDays
            clock = clock[clock.index(after: dash)...]
        }
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        var multiplier = 1.0
        for part in parts.reversed() {
            guard let value = Double(part), value >= 0 else { return nil }
            total += value * multiplier
            multiplier *= 60
        }
        return total + days * 86_400
    }

    /// The last path component, which is what Activity Monitor shows too.
    public static func displayName(for command: String) -> String {
        guard let slash = command.lastIndex(of: "/") else { return command }
        let name = command[command.index(after: slash)...]
        return name.isEmpty ? command : String(name)
    }
}

/// Turns successive `ps` samples into current CPU load per process.
///
/// `ps` has a `pcpu` column, but it is a decaying average over the process's
/// lifetime: a process that has just started spinning reads low, and one that
/// has just stopped reads high for a minute afterwards. That is the opposite
/// of what a monitor is for. Cumulative CPU time is exact, so the load over
/// the last interval is the difference between two samples of it.
public struct ProcessCPUTracker {
    private var previousSeconds: [Int32: Double] = [:]
    private var clock: SampleClock

    /// - Parameter maximumGap: the longest interval that still produces a
    ///   reading; a longer one (sleep) only resets the baseline.
    public init(maximumGap: TimeInterval = 15) {
        clock = SampleClock(maximumGap: maximumGap)
    }

    public mutating func update(with records: [ProcessRecord], at nanoseconds: UInt64) -> [ProcessUsage] {
        let elapsed = clock.lap(at: nanoseconds)
        var seen: [Int32: Double] = [:]
        seen.reserveCapacity(records.count)

        let usages = records.map { record -> ProcessUsage in
            seen[record.pid] = record.cpuSeconds
            var cpu: Double?
            // A pid whose CPU time went down is a different process that
            // inherited a recycled pid; it has no history yet.
            if let elapsed, let previous = previousSeconds[record.pid], record.cpuSeconds >= previous {
                cpu = (record.cpuSeconds - previous) / elapsed * 100
            }
            let path = record.command.hasPrefix("/") ? record.command : nil
            return ProcessUsage(pid: record.pid,
                                name: ProcessListParser.displayName(for: record.command),
                                path: path,
                                cpu: cpu,
                                memoryMegabytes: record.residentKilobytes / 1024)
        }
        // Replacing rather than merging drops exited processes, so the table
        // cannot grow without bound over weeks of uptime.
        previousSeconds = seen
        return usages
    }
}

public enum ProcessRanking {
    /// Highest current CPU first. Processes without a reading yet sort last,
    /// and ties fall back to pid so the order does not shuffle between samples.
    public static func byCPU(_ processes: [ProcessUsage]) -> [ProcessUsage] {
        processes.sorted {
            let left = $0.cpu ?? -1, right = $1.cpu ?? -1
            return left != right ? left > right : $0.pid < $1.pid
        }
    }

    public static func byMemory(_ processes: [ProcessUsage]) -> [ProcessUsage] {
        processes.sorted {
            $0.memoryMegabytes != $1.memoryMegabytes
                ? $0.memoryMegabytes > $1.memoryMegabytes
                : $0.pid < $1.pid
        }
    }

    /// Case- and diacritic-insensitive match on the name, or an exact pid.
    public static func filter(_ processes: [ProcessUsage], matching query: String) -> [ProcessUsage] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return processes }
        if let pid = Int32(needle) {
            return processes.filter { $0.pid == pid || $0.name.contains(needle) }
        }
        return processes.filter {
            $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
