import FeatureCore
import Foundation

/// The draft of the composer: what it holds and has not sent, kept while its chat is off screen, and
/// the messages it takes back to send again.
extension ComposerModel {
    /// Adds messages that never reached the agent after the text of the composer, to send again or
    /// not: one message, as the user would have written them in a row.
    public func restore(_ messages: [String]) {
        guard messages.contains(where: { !Self.isBlank($0) }) else { return }
        text = Self.draft(joining: [text] + messages)
    }

    /// The text of a draft made of parts, the blank ones left out, each separated from the next by
    /// an empty line.
    static func draft(joining parts: [String]) -> String {
        parts.filter { !isBlank($0) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n\n")
    }

    /// Puts back what the composer held and had not sent as its chat showed last: a paste after it
    /// takes the next number. Each part put back keeps the draft as it stands, the others not back
    /// yet, so it is kept whole once they all are.
    func bringBack(_ draft: ComposerDraft) {
        attachments.restore(draft.images)
        pastes = draft.pastes
        nextPasteID = draft.pastes.map(\.id).max() ?? 0
        text = draft.text
        keepDraft()
    }

    /// Keeps what the composer holds and has not sent, for its chat to get it back as it shows again.
    func keepDraft() {
        drafts?.keep(ComposerDraft(text: text, pastes: pastes, images: attachments.images), for: sessionID)
    }
}
