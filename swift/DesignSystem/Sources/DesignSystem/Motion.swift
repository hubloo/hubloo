import SwiftUI

/// The three springs of the app. Every animation uses one of them, so the app moves with one
/// rhythm; nothing pulses, and only a spinner loops, with `rotation`. None overshoots: a column, a
/// page or a card that springs past its place and back reads as a jolt, not a movement.
public enum Motion {
    /// Small state changes: a hover, a chevron that turns.
    public static let quick: Animation = .spring(duration: 0.2, bounce: 0)
    /// Content that appears or moves: a list that grows, a menu, a pasted text that opens.
    public static let standard: Animation = .spring(duration: 0.3, bounce: 0)
    /// The large moves of a whole screen: a sent message that rises, an inspector that slides in.
    public static let ample: Animation = .spring(duration: 0.45, bounce: 0)

    /// The gap between two steps of a chained movement: short enough that the chain reads as one
    /// gesture, long enough that each step is seen to follow the one before.
    public static let stagger: Duration = .milliseconds(140)

    /// The fade of a screen handing over to the one drawn under it: it waits two staggers, so the
    /// screen under it has drawn its content before it shows.
    public static let handOff: Animation = standard.delay(seconds(stagger * 2))

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// The seconds of one steady turn of a spinner, the one animation that loops. Core Animation
    /// plays it, rather than SwiftUI, so it costs the main thread nothing.
    public static let rotationPeriod: Double = 0.9
    /// The time of a quick change, for what AppKit animates: a fade of the conversation.
    public static let quickDuration: TimeInterval = 0.2
}
