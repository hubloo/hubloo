import Foundation

/// The sessions another process still writes, such as the agent in a terminal, which the app shows
/// read-only meanwhile. The store keeps what the last read of the service said, and what a refused
/// message said, until a read says otherwise. The session events of an import say it too, but a
/// replayed event says what was true then: one that disagrees with the store only makes it read
/// the session again.
extension Store {
    /// sessionLiveCode is the code of the error the service answers to a message for a session
    /// another process still writes.
    public nonisolated static let sessionLiveCode = "SESSION_LIVE"
    /// sessionNotFoundCode is the code of the error the service answers for a session it does not
    /// have, deleted or never there; "NOT_FOUND" only says a route is unknown.
    public nonisolated static let sessionNotFoundCode = "SESSION_NOT_FOUND"

    /// isSessionNotFound says error is the answer of a service that does not have the session.
    public nonisolated static func isSessionNotFound(_ error: any Error) -> Bool {
        (error as? APIError)?.code == sessionNotFoundCode
    }

    /// isLive tells whether another process still writes the conversation of the session sessionID,
    /// as the last read of the service or a refused message said.
    public func isLive(_ sessionID: String) -> Bool {
        liveSessionIDs.observedContains(sessionID)
    }

    /// refreshSession asks the service of the session sessionID whether another process still
    /// writes it. Only that is taken from the answer: the rest of the session comes in order from
    /// the stream, which a read may already lag behind.
    public func refreshSession(_ sessionID: String) async throws {
        let session = try await client(for: sessionID).getSession(sessionID)
        guard sessionsByID[sessionID] != nil else { return }
        noteLiveness(of: session)
    }

    func noteLiveness(of session: Hubloo_V1_Session) {
        if session.isLive {
            liveSessionIDs.insert(session.id)
        } else {
            liveSessionIDs.remove(session.id)
        }
    }

    /// noteRefusal marks the session sessionID live when error is the refusal of a message for a
    /// session another process writes.
    func noteRefusal(_ error: any Error, of sessionID: String) {
        guard let error = error as? APIError, error.code == Self.sessionLiveCode else { return }
        liveSessionIDs.insert(sessionID)
    }

    /// importedSessionChanged asks again, for a session open or live, whether another process still
    /// writes it when the import says otherwise than the store: an import that appends to a
    /// conversation sends its items one by one, without a reset that would read the session again.
    func importedSessionChanged(_ session: Hubloo_V1_Session) {
        guard session.isLive != isLive(session.id), holdsItems(of: session.id) || isLive(session.id) else {
            return
        }
        Task { try? await self.refreshSession(session.id) }
    }

    /// itemsWereReset reads again the items an import rewrote, and, for a session open or live,
    /// whether another process still writes it: an import rewrites the items of a conversation as
    /// that process writes it.
    func itemsWereReset(in sessionID: String) {
        guard holdsItems(of: sessionID) || isLive(sessionID) else { return }
        reloadItems(of: sessionID)
        Task { try? await self.refreshSession(sessionID) }
    }
}
