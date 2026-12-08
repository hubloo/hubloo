import Testing

@testable import FeatureCore

/// What the drafts of the composers keep, by session.
@MainActor @Suite struct ComposerDraftsTests {
    @Test func keepsTheDraftOfEachSessionApart() {
        let drafts = ComposerDrafts()
        drafts.keep(ComposerDraft(text: "Pour a"), for: "a")
        drafts.keep(ComposerDraft(pastes: [PastedSnippet(id: 1, text: "un long log")]), for: "b")

        #expect(drafts.draft(of: "a")?.text == "Pour a")
        #expect(drafts.draft(of: "b")?.pastes.count == 1)
        #expect(drafts.draft(of: "c") == nil)
    }

    @Test func anEmptyDraftHoldsNothing() {
        let drafts = ComposerDrafts()
        drafts.keep(ComposerDraft(text: "Pour a"), for: "a")
        drafts.keep(ComposerDraft(), for: "a")

        #expect(drafts.draft(of: "a") == nil)
    }

    @Test func forgetsTheDraftOfASession() {
        let drafts = ComposerDrafts()
        drafts.keep(ComposerDraft(text: "Pour a"), for: "a")
        drafts.keep(ComposerDraft(text: "Pour b"), for: "b")
        drafts.forget("a")

        #expect(drafts.draft(of: "a") == nil)
        #expect(drafts.draft(of: "b")?.text == "Pour b")
    }
}
