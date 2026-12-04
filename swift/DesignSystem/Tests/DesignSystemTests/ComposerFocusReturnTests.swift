#if canImport(AppKit)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// The text of a composer that regains the focus takes it back each time its window takes the
    /// keys again, as the user comes back from another window or app, unless the focus was left in
    /// another text being edited or on a view that keeps it.
    @MainActor
    @Suite struct ComposerFocusReturnTests {
        @Test func theTextTakesTheFocusBackAsItsWindowTakesTheKeysAgain() {
            let scene = Scene(other: Responder())
            scene.window.makeFirstResponder(scene.other)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.view.textView)

            scene.window.makeFirstResponder(nil)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.view.textView, "nothing held the focus")
        }

        @Test func anotherTextBeingEditedKeepsTheFocus() {
            let scene = Scene(other: NSTextView())
            scene.window.makeFirstResponder(scene.other)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.other)
        }

        @Test func aTextThatTakesNoEditsGivesTheFocusBackUnlessItHoldsASelection() throws {
            let other = NSTextView()
            other.string = "an output"
            other.isEditable = false
            let scene = Scene(other: other)
            other.setSelectedRange(NSRange(location: 3, length: 6))
            scene.window.makeFirstResponder(other)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === other, "the selection keeps the focus, which ⌘C copies")

            other.setSelectedRange(NSRange(location: 3, length: 0))
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.view.textView)
        }

        @Test func aViewKeepsTheFocusWhileItSaysSo() {
            let keeper = Keeper()
            let scene = Scene(other: keeper)
            keeper.keepsFocus = true
            scene.window.makeFirstResponder(keeper)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === keeper, "a selection keeps the focus")

            keeper.keepsFocus = false
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.view.textView)
        }

        @Test func aTextThatDoesNotRegainTheFocusLeavesItWhereItIs() {
            let scene = Scene(other: Responder())
            scene.view.regainsFocus = false
            scene.window.makeFirstResponder(scene.other)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.other)
        }

        @Test func aTextThatTakesNoEditsLeavesTheFocusWhereItIs() {
            let scene = Scene(other: Responder())
            scene.view.textView.isEditable = false
            scene.window.makeFirstResponder(scene.other)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.other)
        }

        @Test func aSheetKeepsTheKeysUntilItCloses() {
            let scene = Scene(other: Responder())
            scene.window.makeFirstResponder(scene.other)
            scene.window.openSheet = NSWindow()
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.other)

            scene.window.openSheet = nil
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.view.textView)
        }

        @Test func aRequestWaitingForTheWindowTakesTheFocusFromAViewThatDoesNotKeepIt() {
            let scene = Scene(other: Responder())
            scene.view.requestFocus()
            #expect(scene.view.isFocusPending)
            scene.window.makeFirstResponder(scene.other)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder === scene.view.textView)
            #expect(!scene.view.isFocusPending)
        }

        @Test func aTextThatStopsRegainingTheFocusDropsItsRequest() {
            let scene = Scene(other: Responder())
            scene.view.requestFocus()
            #expect(scene.view.isFocusPending)
            // Its chat is no longer the active one.
            scene.view.regainsFocus = false
            #expect(!scene.view.isFocusPending)
            scene.window.makeFirstResponder(nil)
            scene.window.takeKeys()
            #expect(scene.window.firstResponder !== scene.view.textView)
        }

        @Test func theOwnerLearnsTheTextHoldsTheFocus() {
            let focus = Focus()
            let scene = Scene(other: Responder())
            let coordinator = ComposerInput.Coordinator()
            coordinator.owner = ComposerInput(
                "", text: .constant(""),
                isFocused: Binding(get: { focus.isFocused }, set: { focus.isFocused = $0 }))
            scene.view.textView.input = coordinator
            scene.window.makeFirstResponder(scene.other)
            scene.window.takeKeys()
            #expect(focus.isFocused)
        }

        /// Whether the owner holds the text focused.
        @MainActor
        final class Focus {
            var isFocused = false
        }

        /// A window holding the text of a composer that regains the focus, and another view that
        /// takes the focus.
        @MainActor
        final class Scene {
            let window = ComposerInputTests.FocusWindow()
            let view = InputScrollView()
            let other: NSView

            init(other: NSView) {
                self.other = other
                view.regainsFocus = true
                let content = NSView()
                content.addSubview(view)
                content.addSubview(other)
                window.contentView = content
            }
        }

        /// A view that takes the focus.
        final class Responder: NSView {
            override var acceptsFirstResponder: Bool { true }
        }

        /// A view that takes the focus, and keeps it as told.
        final class Keeper: NSView, FocusKeeping {
            var keepsFocus = false
            override var acceptsFirstResponder: Bool { true }
        }
    }
#endif
