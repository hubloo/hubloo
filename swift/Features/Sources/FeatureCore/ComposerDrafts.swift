import Foundation

/// ComposerDraft is what the composer of a session holds and has not sent: its text, the long texts
/// pasted as pills and the images attached.
public struct ComposerDraft: Equatable, Sendable {
    /// text is what is written in the text of the composer.
    public var text: String
    /// pastes are the long texts pasted, in the order they came.
    public var pastes: [PastedSnippet]
    /// images are the images attached, ready for the service.
    public var images: [AttachedImage]

    /// init makes the draft of a text, its pastes and its images.
    public init(text: String = "", pastes: [PastedSnippet] = [], images: [AttachedImage] = []) {
        self.text = text
        self.pastes = pastes
        self.images = images
    }

    /// isEmpty says the draft holds nothing at all.
    public var isEmpty: Bool { text.isEmpty && pastes.isEmpty && images.isEmpty }
}

/// ComposerDrafts keep, by the id of each session, what its composer holds and has not sent, until
/// the app quits: the chat of a session builds its composer again each time it shows, which gets
/// the draft back. The composer writes it at each change rather than as its chat leaves, since the
/// chat that shows next may build its own before the one leaving is gone.
@MainActor
public final class ComposerDrafts {
    private var drafts: [String: ComposerDraft] = [:]

    public init() {}

    /// draft is what the composer of the session sessionID left, nil when it left nothing.
    public func draft(of sessionID: String) -> ComposerDraft? {
        drafts[sessionID]
    }

    /// keep holds draft for the composer of the session sessionID; an empty one holds nothing.
    public func keep(_ draft: ComposerDraft, for sessionID: String) {
        drafts[sessionID] = draft.isEmpty ? nil : draft
    }

    /// forget drops the draft of the session sessionID, which the user is done with.
    public func forget(_ sessionID: String) {
        drafts[sessionID] = nil
    }
}
