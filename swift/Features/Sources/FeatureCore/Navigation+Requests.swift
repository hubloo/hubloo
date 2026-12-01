import Foundation

extension Navigation {
    /// MainChatRequest asks the chat of a session to show the conversation of the session's own
    /// agent rather than the chat of a sub-agent open in it. Each request differs from the one
    /// before, even for the same session.
    public struct MainChatRequest: Equatable, Sendable {
        /// sessionID is the session whose conversation shows.
        public let sessionID: String
        /// serial tells the request from the one before.
        let serial: Int
    }

    /// ComposerFocusRequest asks the composer of a session for the focus of the keyboard: the
    /// active chat that the keys moved to, or a chat just placed in a group. Each request differs from
    /// the one before, even for the same session.
    public struct ComposerFocusRequest: Equatable, Sendable {
        /// sessionID is the session whose composer takes the focus.
        public let sessionID: String
        /// serial tells the request from the one before.
        let serial: Int
    }

    /// Placed tells a session placed in a group, each one apart from the one before.
    public struct Placed: Equatable, Sendable {
        /// sessionID is the session placed.
        public let sessionID: String
        /// serial tells the placement from the one before.
        let serial: Int
    }
}
