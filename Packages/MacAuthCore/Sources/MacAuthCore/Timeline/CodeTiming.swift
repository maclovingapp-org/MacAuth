import Foundation

/// Time arithmetic shared by every row. Codes depend only on Unix time, so
/// time zones and daylight-saving changes are irrelevant.
public enum CodeTiming {
    public static func step(at date: Date, period: Int) -> UInt64 {
        let seconds = max(0, Int64(date.timeIntervalSince1970.rounded(.down)))
        return UInt64(seconds) / UInt64(max(1, period))
    }

    /// Whole seconds until the current code expires (1…period).
    public static func secondsRemaining(at date: Date, period: Int) -> Int {
        let period = max(1, period)
        let seconds = max(0, Int64(date.timeIntervalSince1970.rounded(.down)))
        return period - Int(seconds % Int64(period))
    }

    /// Fraction of the current period remaining, 0…1, in whole-second steps
    /// so progress indicators change at most once per second.
    public static func fractionRemaining(at date: Date, period: Int) -> Double {
        Double(secondsRemaining(at: date, period: period)) / Double(max(1, period))
    }

    /// The next instant at which any of `periods` rolls over.
    public static func nextBoundary(after date: Date, periods: some Sequence<Int>) -> Date? {
        let now = date.timeIntervalSince1970
        var best: Double?
        for period in Set(periods) where period > 0 {
            let next = (floor(now / Double(period)) + 1) * Double(period)
            best = min(best ?? next, next)
        }
        return best.map { Date(timeIntervalSince1970: $0) }
    }
}

/// Detects meaningful wall-clock changes (manual Date & Time edits, large NTP
/// corrections) by comparing wall-clock progress with monotonic progress.
public struct ClockJumpDetector: Sendable {
    public static let threshold: TimeInterval = 5

    private var lastWall: Date?
    private var lastMonotonic: ContinuousClock.Instant?

    public init() {}

    /// Returns the jump in seconds (positive = clock moved forward) when it
    /// exceeds the threshold, otherwise `nil`.
    public mutating func observe(wall: Date, monotonic: ContinuousClock.Instant) -> TimeInterval? {
        defer {
            lastWall = wall
            lastMonotonic = monotonic
        }
        guard let lastWall, let lastMonotonic else { return nil }
        let elapsed = monotonic - lastMonotonic
        let monotonicSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let drift = wall.timeIntervalSince(lastWall) - monotonicSeconds
        return abs(drift) >= Self.threshold ? drift : nil
    }
}
