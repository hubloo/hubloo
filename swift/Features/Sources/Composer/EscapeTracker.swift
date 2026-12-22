import FeatureCore

/// EscapeTracker tells a single press of Escape, which stops the agent, from a double press, which
/// starts the rewind.
public struct EscapeTracker: Sendable {
    /// What a press of Escape means.
    public enum Press: Sendable, Equatable {
        case single
        case double
    }

    /// The longest gap between the two presses of a double press.
    public let window: Duration
    private var last: ContinuousClock.Instant?

    public init(window: Duration = .milliseconds(450)) {
        self.window = window
    }

    /// Forgets the last press: the press that closed a list is not the first of a double press.
    public mutating func reset() {
        last = nil
    }

    /// Records a press at the given instant. The press after a double press starts again.
    public mutating func press(at instant: ContinuousClock.Instant = .now) -> Press {
        if let last, instant - last <= window {
            self.last = nil
            return .double
        }
        last = instant
        return .single
    }
}

extension Navigation {
    /// returnToTasks goes back to the tasks from the chat of the session sessionID, opened from them,
    /// once the second press of Escape that starts the rewind can no longer come. It says whether it
    /// took the key.
    @discardableResult
    public func returnToTasks(from sessionID: String) -> Bool {
        returnToTasks(from: sessionID, after: EscapeTracker().window)
    }
}
