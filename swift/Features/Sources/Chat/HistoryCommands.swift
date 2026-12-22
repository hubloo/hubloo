import Foundation
import Kit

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
        case .conversationAndCode: String(localized: "Conversation and Code", bundle: #bundle)
        case .conversation: String(localized: "Conversation Only", bundle: #bundle)
        case .code: String(localized: "Code Only", bundle: #bundle)
        }
    }

    /// The mode of the rewind the service runs.
    var mode: Hubloo_V1_RewindMode {
        switch self {
        case .conversationAndCode: .conversationAndCode
        case .conversation: .conversation
        case .code: .code
        }
    }
}

/// HistoryCommands go back in the history of a session: rewind to a message of the user, or start a
/// new session from it. The Store sends them to the service of the session; the tests record them.
@MainActor
public protocol HistoryCommands: AnyObject {
    /// Goes back to the message itemID, restoring what scope says, and returns the texts of the
    /// messages the user typed that waited in the queue of the agent and left with the conversation,
    /// which it never gets. A message a button of a card sent is left out: its text is the sentence
    /// the agent was given, never words of the user to send again, and the button is there to click
    /// again. So is one another agent or the service sent.
    @discardableResult
    func rewind(_ sessionID: String, to itemID: String, scope: RewindScope) async throws -> [String]
    /// Starts a new session from the message itemID and returns its id.
    func fork(_ sessionID: String, from itemID: String) async throws -> String
}

/// HistoryUnavailable is the error of a history command on a message the service cannot name: one
/// it never gave an identifier, such as a message imported from the history.
public struct HistoryUnavailable: Error, Equatable {}

extension Store: HistoryCommands {
    @discardableResult
    public func rewind(_ sessionID: String, to itemID: String, scope: RewindScope) async throws -> [String] {
        try await rewind(sessionID, toMessage: clientMessageID(of: itemID, in: sessionID), mode: scope.mode)
            .filter { !$0.hasCardAction && !$0.hasSender }.map(\.text)
    }

    public func fork(_ sessionID: String, from itemID: String) async throws -> String {
        try await fork(sessionID, fromMessage: clientMessageID(of: itemID, in: sessionID))
    }

    /// The identifier the app gave the message of the user itemID, by which the service knows it.
    private func clientMessageID(of itemID: String, in sessionID: String) throws -> String {
        let message = ownItems(of: sessionID).first { $0.id == itemID }?.userMessage
        guard let id = message?.clientMessageID, !id.isEmpty else { throw HistoryUnavailable() }
        return id
    }
}
