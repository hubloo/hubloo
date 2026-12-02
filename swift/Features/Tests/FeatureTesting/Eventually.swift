import Foundation
import Testing

/// hangGuard bounds every wait of a test. What a test waits for lands within a few hops in
/// practice, but a busy machine, as a CI runner testing every package side by side, holds those
/// hops for seconds: the guard only bounds a hang, and a wait ends as soon as its condition holds.
public let hangGuard = Duration.seconds(30)

/// hangCeiling bounds a wait on the clock, whatever its pauses: well above the minute or so a test
/// laying a window out holds the main actor at background priority, it ends a wait that fails
/// behind such a hold, or reads an expensive condition, in a few minutes rather than many.
private let hangCeiling = Duration.seconds(300)

/// eventually waits until condition holds, recording an issue when it still does not once its
/// pauses add up to the hang guard, or once the hang ceiling passes on the clock. Concurrency gives
/// no other way to wait for work another task does. The guard counts the pauses rather than the
/// clock: a test that holds the main actor, as one that lays a window out, holds the wait and the
/// work it waits for alike, and spends none of it. The pauses grow to ten milliseconds, so that the
/// hundreds of tests waiting at once leave the cores to the work they wait for.
public func eventually(
    _ what: String, isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    let ceiling = ContinuousClock.now + hangCeiling
    var waited = Duration.zero
    var pause = Duration.milliseconds(1)
    while true {
        if await condition() { return }
        guard waited < hangGuard, ContinuousClock.now < ceiling else { break }
        try? await Task.sleep(for: pause)
        waited += pause
        pause = min(pause * 2, .milliseconds(10))
    }
    Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
}

/// runMainLoop runs the main run loop, a slice of seconds at a time, until condition holds or the
/// hang guard passes; returns whether condition holds. A test that drives AppKit from the main
/// thread waits this way for what lands through the run loop, as the layouts of SwiftUI.
@MainActor @discardableResult
public func runMainLoop(slice: TimeInterval = 0.000_5, until condition: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + hangGuard
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: slice))
    }
    return true
}
