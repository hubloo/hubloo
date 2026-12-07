import AppKit
import FeatureCore
import Testing

@testable import Shell

/// A press anywhere in a chat leaves the user typing: it leaves the focus where the press put it,
/// or gives it to the composer of the chat when it went elsewhere or nowhere.
@MainActor @Suite struct PressFocusTests {
    @Test func aPressInAChatAloneGivesTheFocusToItsComposerWhenItLeftItNowhere() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        let chat = try #require(app.activations.first, "a chat alone follows its presses")
        let before = app.navigation.composerFocusRequest

        // A press that leaves the focus in the composer, as a click on the conversation, leaves it.
        chat.take(try app.press(in: chat))
        app.finishPresses()
        #expect(app.navigation.composerFocusRequest == before)
        #expect(app.focusedField === composer)

        // A press after which the focus lies nowhere, as the conversation gives it up once a click
        // lets go of its selection, gives it back to the composer.
        app.window.makeFirstResponder(nil)
        chat.take(try app.press(in: chat))
        app.finishPresses()
        #expect(app.navigation.composerFocusRequest != before)
        try await app.settle { $0.focusedField === composer }
        #expect(app.navigation.selectedSessionID == "s1")
    }

    @Test func aPressInAChatOfAGroupWhileAnotherHoldsTheFocusGivesItToItsComposer() async throws {
        let app = FocusWindow(on: .session("s3"), groups: [ChatGroup(id: "g", sessionIDs: ["s1", "s3"])])
        try await app.settle { $0.fields.count == 2 && $0.focusedField === $0.fields.last }
        let left = try #require(app.fields.first)
        let chat = try #require(app.activations.first, "the chat on the left")
        chat.take(try app.press(in: chat))
        app.finishPresses()
        try await app.settle { $0.focusedField === left }
        #expect(app.navigation.selectedSessionID == "s1")
    }
}
