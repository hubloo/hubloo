import SwiftUI

/// The three springs of the app. Every animation uses one of them, so the app moves with one
/// rhythm; nothing pulses, and only a spinner loops, with `rotation`.
public enum Motion {
    /// Small state changes: a hover, a chip that opens, a chevron that turns.
    public static let quick: Animation = .spring(duration: 0.2, bounce: 0)
    /// Content that appears or moves: a detail that unfolds, a list that grows, a menu.
    public static let standard: Animation = .spring(duration: 0.35, bounce: 0.1)
    /// The large moves of a whole screen: a sent message that rises, an inspector that slides in.
    public static let ample: Animation = .spring(duration: 0.55, bounce: 0.2)

    /// The steady turn of a spinner, the one animation that loops.
    public static let rotation: Animation = .linear(duration: 0.9).repeatForever(autoreverses: false)
}
