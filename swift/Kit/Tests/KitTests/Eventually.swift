import Testing

/// Waits until condition holds, recording an issue when it still does not after thirty seconds.
/// Concurrency gives no other way to wait for work another task does. The condition holds within a
/// few hops in practice, but a busy machine, as a CI runner testing every package side by side,
/// holds those hops for seconds: the bound only guards against a hang, and the condition is read
/// once more past it. The pauses between two reads grow to ten milliseconds, so that the hundreds of
/// tests waiting at once leave the cores to the work they wait for.
func eventually(
    _ what: String, isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    let deadline = ContinuousClock.now + .seconds(30)
    var pause = Duration.milliseconds(1)
    while true {
        if await condition() { return }
        guard ContinuousClock.now < deadline else { break }
        try? await Task.sleep(for: pause)
        pause = min(pause * 2, .milliseconds(10))
    }
    Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
}
