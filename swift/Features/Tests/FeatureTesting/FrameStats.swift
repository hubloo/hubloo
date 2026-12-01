import Foundation

/// FrameStats sums up the frames of a measurement.
public struct FrameStats: CustomStringConvertible, Sendable {
    /// The number of frames.
    public let count: Int
    /// The work of the median frame, in milliseconds.
    public let median: Double
    /// The work of the frame at the 95th percentile, in milliseconds.
    public let p95: Double
    /// The work of the frame at the 99th percentile, in milliseconds.
    public let p99: Double
    /// The work of the longest frame, in milliseconds.
    public let worst: Double
    /// The work of all the frames, in milliseconds.
    public let total: Double
    /// The share of the frames over the budget.
    public let hitchRate: Double
    /// The time over the budget, in milliseconds per second of frames: the hitch time ratio of
    /// Instruments.
    public let hitchTimeRatio: Double

    /// FrameStats sums up the work of each frame, against the time of a frame budget.
    public init(_ durations: [Duration], budget: Duration = .microseconds(8_333)) {
        let milliseconds = durations.map { $0 / .milliseconds(1) }.sorted()
        let limit = budget / .milliseconds(1)
        count = milliseconds.count
        median = milliseconds.isEmpty ? 0 : milliseconds[milliseconds.count / 2]
        p95 = milliseconds.isEmpty ? 0 : milliseconds[min(milliseconds.count - 1, milliseconds.count * 95 / 100)]
        p99 = milliseconds.isEmpty ? 0 : milliseconds[min(milliseconds.count - 1, milliseconds.count * 99 / 100)]
        worst = milliseconds.last ?? 0
        total = milliseconds.reduce(0, +)
        let over = milliseconds.filter { $0 > limit }
        hitchRate = milliseconds.isEmpty ? 0 : Double(over.count) / Double(count)
        let seconds = Double(count) * limit / 1_000
        hitchTimeRatio = seconds == 0 ? 0 : over.map { $0 - limit }.reduce(0, +) / seconds
    }

    /// description is the line a measurement prints.
    public var description: String {
        String(
            format:
                "frames=%d median=%.2fms p95=%.2fms p99=%.2fms worst=%.2fms total=%.0fms hitches=%.1f%% hitch-time=%.1fms/s",
            count, median, p95, p99, worst, total, hitchRate * 100, hitchTimeRatio)
    }
}
