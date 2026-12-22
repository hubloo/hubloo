import FeatureCore

/// SmallChatStart is how far the first message of the small chat of a task has gone, which decides
/// when its session takes the place of the empty one.
public enum SmallChatStart: Hashable, Sendable {
    /// Nothing was sent, or it was refused: the message is in the field.
    case waiting
    /// The message is on its way, its movement playing.
    case sending
    /// The message is in place, and the session of the given id may show.
    case started(String)

    /// sessionToShow is the session the column shows, held the one the store knows of the task: none
    /// while the first message moves into place, and the one just created even before the store holds
    /// it, its event late or lost.
    public func sessionToShow(held: String?) -> String? {
        switch self {
        case .waiting: held
        case .sending: nil
        case .started(let id): held ?? id
        }
    }
}
