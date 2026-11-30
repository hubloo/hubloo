import DesignSystem
import SwiftUI

/// SendChoreography paces the one movement that sends the first message of a new session, so it
/// reads as a single gesture: the welcome leaves upwards while the composer slides to the bottom and
/// widens, the message rises from the field into its bubble with a light bounce, then the activity
/// line appears and the window may open the session, whose inspector slides in. With the animations
/// turned off in the settings, the screen goes straight to the end, without waiting.
public enum SendChoreography {
    /// Stage is how far the movement has gone, in the order the stages follow one another.
    public enum Stage: Int, Comparable, CaseIterable, Sendable {
        /// The user writes: the welcome and the composer stand in the middle.
        case composing
        /// The welcome leaves and the composer docks at the bottom, the message still in its field.
        case departing
        /// The message rises from the field into its bubble at the top of the conversation.
        case rising
        /// The message is in place; the activity line shows and the session may open.
        case settled

        public static func < (lhs: Stage, rhs: Stage) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        /// showsWelcome says the "Machine / Dossier" line and the question are on screen.
        public var showsWelcome: Bool { self == .composing }
        /// isDocked says the composer sits at the bottom, as wide as the conversation.
        public var isDocked: Bool { self >= .departing }
        /// showsMessageInField says the sent message still lies where it was typed.
        public var showsMessageInField: Bool { self == .departing }
        /// showsBubble says the sent message stands in its bubble in the conversation.
        public var showsBubble: Bool { self >= .rising }
        /// showsActivity says the activity line is on screen.
        public var showsActivity: Bool { self == .settled }
    }

    /// Step is one stage of the movement, reached delay after the step before it.
    public struct Step: Equatable, Sendable {
        /// stage is the stage reached.
        public let stage: Stage
        /// delay is the wait after the step before.
        public let delay: Duration

        /// Step reaches stage after delay.
        public init(_ stage: Stage, after delay: Duration = .zero) {
            self.stage = stage
            self.delay = delay
        }
    }

    /// steps are the stages the screen goes through once the message is sent, or back to the
    /// composing when it is not (or no longer, after a refusal). Without animations, the screen
    /// reaches the last stage at once.
    public static func steps(isSent: Bool, animated: Bool) -> [Step] {
        guard isSent else { return [Step(.composing)] }
        guard animated else { return [Step(.settled)] }
        return [
            Step(.departing),
            Step(.rising, after: Motion.stagger),
            Step(.settled, after: Motion.stagger * 2),
        ]
    }

    /// animation is the movement into stage, nil without animations: the departure and the return
    /// take the spring of content that moves, the rise the ample one with its bounce, the activity
    /// line the quick one.
    public static func animation(into stage: Stage, animated: Bool) -> Animation? {
        guard animated else { return nil }
        switch stage {
        case .composing, .departing: return Motion.standard
        case .rising: return Motion.ample
        case .settled: return Motion.quick
        }
    }

    /// sessionToOpen is the session the window opens: the created one, once the store holds it and
    /// the message is in place, so the swap to the chat never cuts the movement short.
    public static func sessionToOpen(at stage: Stage, appeared sessionID: String?) -> String? {
        stage == .settled ? sessionID : nil
    }
}
