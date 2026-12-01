import Foundation

/// SystemClock is the clock the app waits on wherever the tests may drive time by hand instead.
public enum SystemClock {
    /// sleep waits for a duration on the clock of the system, and throws once the task is
    /// cancelled. The initializers take it as their default rather than a closure of their own: a
    /// closure literal given as the default sleep of an observable main-actor type aborts a debug
    /// build when it runs ("freed pointer was not the last allocation").
    public static let sleep: @Sendable (Duration) async throws -> Void = { duration in
        try await Task.sleep(for: duration)
    }

    /// now reads the time of the system, as sleep waits on it.
    public static let now: @Sendable () -> Date = { Date() }
}
