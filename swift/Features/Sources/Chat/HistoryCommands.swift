import Foundation

/// RewindScope is what a rewind restores.
public enum RewindScope: Sendable, Equatable, CaseIterable {
    /// Conversation et code.
    case conversationAndCode
    /// Conversation seule.
    case conversation
    /// Code seul.
    case code

    /// The label of its answer in the dock.
    public var title: String {
        switch self {
        case .conversationAndCode: "Conversation et code"
        case .conversation: "Conversation seule"
        case .code: "Code seul"
        }
    }
}

/// HistoryCommands go back in the history of a session: rewind to a message of the user, or start a
/// new session from it. The service has no route for them yet: UnavailableHistoryCommands refuses
/// them until it does, and the screens keep their flows ready.
@MainActor
public protocol HistoryCommands: AnyObject {
    /// Goes back to the message itemID, restoring what scope says.
    func rewind(_ sessionID: String, to itemID: String, scope: RewindScope) async throws
    /// Starts a new session from the message itemID and returns its id.
    func fork(_ sessionID: String, from itemID: String) async throws -> String
}

/// HistoryUnavailable is the error of a history command the service cannot run yet.
public struct HistoryUnavailable: Error, Equatable {}

/// UnavailableHistoryCommands refuses every history command.
public final class UnavailableHistoryCommands: HistoryCommands {
    public init() {}

    public func rewind(_ sessionID: String, to itemID: String, scope: RewindScope) async throws {
        throw HistoryUnavailable()
    }

    public func fork(_ sessionID: String, from itemID: String) async throws -> String {
        throw HistoryUnavailable()
    }
}
