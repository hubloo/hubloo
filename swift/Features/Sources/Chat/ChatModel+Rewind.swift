import Foundation
import Kit

/// The rewind of the chat: the reader goes back to one of their messages, and the conversation is
/// restored to before it.
extension ChatModel {
    /// The messages of the user the rewind may go back to.
    var rewindCandidates: [UserRow] {
        rows.compactMap { row in
            if case .user(let user) = row, user.canGoBack { return user }
            return nil
        }
    }

    /// Starts the rewind: the chat fades but for the messages of the user, the last one chosen.
    public func startRewind() {
        guard openedAgent == nil else { return }
        rewind = RewindState(candidates: rewindCandidates)
    }

    /// ↑ and ↓: chooses an earlier or a later message.
    public func moveRewind(by offset: Int) {
        rewind?.move(by: offset)
    }

    /// Return: the dock asks what to restore.
    public func confirmRewind() {
        rewind?.isConfirming = true
    }

    /// Escape, or Annuler: leaves the rewind.
    public func cancelRewind() {
        rewind = nil
    }

    /// Rewinds to the chosen message, restoring what scope says. The messages the user typed that
    /// waited in the queue of the agent and left with the conversation come back to the composer, to
    /// send again or not; those a button of a card sent do not.
    public func performRewind(_ scope: RewindScope) async {
        guard let target = rewind?.selected, let itemID = target.itemID else { return }
        rewind = nil
        await run(refusal: Self.rewindRefused) {
            let dropped = try await self.history.rewind(self.sessionID, to: itemID, scope: scope)
            self.composer.restore(dropped)
        }
    }
}
