import Foundation

public struct DataPoint: Equatable {
    public let time: Date
    public let value: Double

    public init(time: Date, value: Double) {
        self.time = time
        self.value = value
    }
}

/// How far back a history graph reaches.
public enum HistoryRange: String, CaseIterable, Identifiable {
    case minute = "1m", tenMinutes = "10m", hour = "1h"

    public var id: String { rawValue }

    /// The width of the window, in seconds.
    public var span: TimeInterval {
        switch self {
        case .minute: return 60
        case .tenMinutes: return 600
        case .hour: return 3600
        }
    }

    /// Seconds averaged into each point. Every range ends up with about sixty
    /// points, which is as many as a 150pt-wide graph can show anyway.
    public var resolution: TimeInterval {
        switch self {
        case .minute: return 1
        case .tenMinutes: return 10
        case .hour: return 60
        }
    }
}

/// A metric's recent past at several resolutions at once.
///
/// Keeping an hour of one-second samples per metric would be 3,600 points to
/// store, publish and draw every second for a graph 150 points wide. Instead
/// each range keeps its own ring of averaged buckets, so memory and drawing
/// cost stay the same whichever range is on screen — about sixty points each.
public struct MetricHistory: Equatable {
    private var tiers: [Tier]

    public init() {
        tiers = HistoryRange.allCases.map {
            Tier(resolution: $0.resolution, capacity: Int(($0.span / $0.resolution).rounded()) + 1)
        }
    }

    public mutating func append(_ value: Double, at time: Date) {
        guard value.isFinite else { return }
        for index in tiers.indices { tiers[index].add(value, at: time) }
    }

    /// Completed buckets plus the one still filling, oldest first. Including
    /// the open bucket keeps the line reaching the present at coarse
    /// resolutions instead of lagging by up to a minute.
    public func points(for range: HistoryRange) -> [DataPoint] {
        guard let tier = tiers.first(where: { $0.resolution == range.resolution }) else { return [] }
        return tier.allPoints
    }

    /// The most recent raw sample.
    public var latest: DataPoint? { tiers.first?.lastSample }

    private struct Tier: Equatable {
        let resolution: TimeInterval
        let capacity: Int
        var completed: [DataPoint] = []
        var bucket: Int64?
        var sum = 0.0
        var count = 0
        var lastSample: DataPoint?

        mutating func add(_ value: Double, at time: Date) {
            let index = Int64((time.timeIntervalSince1970 / resolution).rounded(.down))
            if let bucket, bucket != index { flush() }
            bucket = index
            sum += value
            count += 1
            lastSample = DataPoint(time: time, value: value)
        }

        private var openPoint: DataPoint? {
            guard count > 0, let lastSample else { return nil }
            return DataPoint(time: lastSample.time, value: sum / Double(count))
        }

        var allPoints: [DataPoint] {
            guard let openPoint else { return completed }
            return completed + [openPoint]
        }

        private mutating func flush() {
            if let point = openPoint {
                completed.append(point)
                if completed.count > capacity {
                    completed.removeFirst(completed.count - capacity)
                }
            }
            sum = 0
            count = 0
        }
    }
}

/// Places history points on a time axis.
public enum HistoryLayout {
    /// The points that fall inside `range`, ending at the newest one, each
    /// paired with its horizontal position as a fraction (0 = the left edge,
    /// `span` ago; 1 = now).
    ///
    /// Spacing by time rather than by index is what keeps a gap honest: after
    /// the Mac sleeps, an index-spaced hour graph would butt the morning
    /// straight against last night and silently compress the time between.
    ///
    /// The points come back as runs: a new run starts wherever consecutive
    /// points are more than three buckets apart, so the graph leaves the gap
    /// empty rather than drawing a confident straight line across it.
    public static func segments(of points: [DataPoint], in range: HistoryRange) -> [[HistoryPosition]] {
        guard let end = points.last?.time else { return [] }
        let start = end.addingTimeInterval(-range.span)
        let breakAfter = range.resolution * 3

        var runs: [[HistoryPosition]] = []
        var previousTime: Date?
        for point in points {
            let offset = point.time.timeIntervalSince(start)
            guard offset >= 0 else { continue }
            let position = HistoryPosition(fraction: min(offset / range.span, 1), value: point.value)
            if let previousTime, point.time.timeIntervalSince(previousTime) <= breakAfter, !runs.isEmpty {
                runs[runs.count - 1].append(position)
            } else {
                runs.append([position])
            }
            previousTime = point.time
        }
        return runs
    }
}

public struct HistoryPosition: Equatable {
    /// 0 is the left edge of the window, 1 the newest point.
    public let fraction: Double
    public let value: Double

    public init(fraction: Double, value: Double) {
        self.fraction = fraction
        self.value = value
    }
}
