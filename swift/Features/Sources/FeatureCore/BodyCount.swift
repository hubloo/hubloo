/// BodyCount counts the evaluations of the bodies of the views that frame every session: the
/// window, the sidebar, the inspector and the composer. Each should be drawn again only for a change
/// it shows, never for an event of a session it does not show; the performance tests of the window
/// count them while sessions stream. It counts nothing until a test turns it on.
@MainActor
public enum BodyCount {
    /// Counted names the views counted.
    public enum Counted: String, CaseIterable, Sendable {
        case window, sidebar, inspector, composer
    }

    /// isCounting turns the counting on.
    public static var isCounting = false
    /// counts are the evaluations of each body since the last reset.
    public private(set) static var counts: [Counted: Int] = [:]

    /// record counts an evaluation of the body of view, while counting is on.
    public static func record(_ view: Counted) {
        guard isCounting else { return }
        counts[view, default: 0] += 1
    }

    /// reset sets every count back to zero.
    public static func reset() {
        counts = [:]
    }
}
