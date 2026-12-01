import Foundation

/// RunBudget is what a run of a measurement must hold, as its test asserts it, and how far a run
/// that misses it stands.
public protocol RunBudget {
    /// Run is what a run measures.
    associatedtype Run

    /// holds says run keeps every bound of the budget.
    func holds(_ run: Run) -> Bool

    /// overrun is how far run stands from the budget: the largest share of its bound a measure
    /// takes, past 1 for a bound missed.
    func overrun(_ run: Run) -> Double
}

/// FrameBudget is what the frames of a measurement must hold: their 95th and 99th percentiles under
/// a bound each, their share of hitches at most another. A bound left out holds whatever the frames.
public struct FrameBudget: RunBudget, Sendable {
    /// The bound of the 95th percentile, in milliseconds.
    public var p95: Double?
    /// The bound of the 99th percentile, in milliseconds.
    public var p99: Double?
    /// The most share of hitches.
    public var hitchRate: Double?

    /// FrameBudget bounds the percentiles and the hitches given.
    public init(p95: Double? = nil, p99: Double? = nil, hitchRate: Double? = nil) {
        self.p95 = p95
        self.p99 = p99
        self.hitchRate = hitchRate
    }

    /// holds says stats keep every bound: each percentile under its own, the hitches at most theirs,
    /// as the budget tests assert them.
    public func holds(_ stats: FrameStats) -> Bool {
        (p95.map { stats.p95 < $0 } ?? true) && (p99.map { stats.p99 < $0 } ?? true)
            && (hitchRate.map { stats.hitchRate <= $0 } ?? true)
    }

    /// overrun is the largest share of its bound a percentile or the hitches of stats take.
    public func overrun(_ stats: FrameStats) -> Double {
        [
            p95.map { share(stats.p95, of: $0) }, p99.map { share(stats.p99, of: $0) },
            hitchRate.map { share(stats.hitchRate, of: $0) },
        ]
        .compactMap(\.self).max() ?? 0
    }

    private func share(_ value: Double, of bound: Double) -> Double {
        bound > 0 ? value / bound : (value > 0 ? .infinity : 0)
    }
}

/// WorkBudget bounds the work of a measurement, as the opening of a session: a run holds it under
/// the bound.
public struct WorkBudget: RunBudget, Sendable {
    /// The most work a run may take.
    public let bound: Duration

    /// WorkBudget holds a work under bound.
    public init(_ bound: Duration) {
        self.bound = bound
    }

    /// holds says work is under the bound.
    public func holds(_ work: Duration) -> Bool {
        work < bound
    }

    /// overrun is the share of the bound work takes.
    public func overrun(_ work: Duration) -> Double {
        work / bound
    }
}

/// bestRun measures at most attempts runs, running between before each run after the first, and
/// keeps the first run that holds the whole budget, else the run closest to it: the lowest overrun,
/// the earliest of equals. A busy machine slows one run, which the next makes up for; a regression
/// slows them all.
public func bestRun<Budget: RunBudget>(
    of attempts: Int, within budget: Budget, between: () -> Void = {}, _ measure: () throws -> Budget.Run
) rethrows -> Budget.Run {
    var best = try measure()
    guard !budget.holds(best) else { return best }
    for _ in 1..<max(attempts, 1) {
        between()
        let run = try measure()
        if budget.holds(run) { return run }
        if budget.overrun(run) < budget.overrun(best) { best = run }
    }
    return best
}
