#if canImport(AppKit)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// A text edited where it stands keeps what was typed on Return or as the field is left, and gives
    /// it up on Escape. SwiftUI edits the fields of all its windows with one field editor: these tests
    /// run one at a time.
    @MainActor @Suite(.serialized) struct EditableTextTests {
        @Test(arguments: [EditableTextRole.title, .text, .name])
        func opensOnItsTextSelectedAndKeepsWhatReturnEnds(role: EditableTextRole) async throws {
            let text = await HostedText("New task", role: role)
            let editor = try #require(text.editor)
            #expect(editor.string == "New task")
            #expect(editor.selectedRange() == NSRange(location: 0, length: 8), "typing replaces the name")

            await text.type(" Share a ride ")
            await text.press(.return)

            #expect(text.kept == ["Share a ride"], "trimmed, and once")
            #expect(text.ended == 1)
            #expect(text.editor == nil, "the field closed")
        }

        @Test func leavingTheFieldKeepsTheText() async throws {
            let text = await HostedText("Share", role: .text)
            try #require(text.editor != nil)
            await text.type("Share a ride")
            await text.leave()
            #expect(text.kept == ["Share a ride"])
            #expect(text.ended == 1)
        }

        @Test(arguments: [EditableTextRole.title, .text, .name])
        func aTextThatCannotBeKeptComesBackInItsField(role: EditableTextRole) async throws {
            let text = await HostedText("Share", role: role, refuses: true)
            try #require(text.editor != nil)
            await text.type("Share a ride")
            await text.press(.return)
            let field = try #require(text.field)
            #expect(field.stringValue == "Share a ride")
            #expect(text.editor == nil, "the focus stays where the user went since")
            #expect(text.ended == 0, "the page goes on naming it")

            text.refuses = false
            text.focus(field)
            await text.press(.return)
            #expect(text.kept == ["Share a ride"], "Return tries again")
            #expect(text.ended == 1)
        }

        @Test func aLineOfAListThatCannotBeAddedComesBack() async throws {
            let text = await HostedText("", role: .text, keepsEditing: true, refuses: true)
            try #require(text.editor != nil)
            await text.type("One")
            await text.press(.return)
            #expect(text.editor?.string == "One")
        }

        @Test(arguments: [EditableTextRole.title, .text, .name])
        func aPageThatLeavesKeepsTheText(role: EditableTextRole) async throws {
            let text = await HostedText("Share", role: role)
            try #require(text.editor != nil)
            await text.type("Share a ride")
            await text.removeFromPage()
            #expect(text.kept == ["Share a ride"], "once")
        }

        @Test(arguments: [EditableTextRole.title, .text])
        func escapeGivesTheTextUp(role: EditableTextRole) async throws {
            let text = await HostedText("Share", role: role)
            try #require(text.editor != nil)
            await text.type("Never kept")
            await text.press(.escape)
            #expect(text.kept.isEmpty)
            #expect(text.ended == 1)
            #expect(text.editor == nil)
        }

        @Test func aTextLeftAsItWasIsNotSent() async throws {
            let text = await HostedText("Share", role: .title)
            try #require(text.editor != nil)
            await text.press(.return)
            #expect(text.kept.isEmpty)
            #expect(text.ended == 1)
        }

        @Test func aListThatGrowsTakesOneTextAfterTheOther() async throws {
            let text = await HostedText("", role: .text, keepsEditing: true)
            try #require(text.editor != nil)
            await text.type("One")
            await text.press(.return)
            #expect(text.editor?.string.isEmpty == true, "the field stays open, empty")
            await text.type("Two")
            await text.press(.return)
            #expect(text.kept == ["One", "Two"])
            await text.press(.return)
            #expect(text.kept == ["One", "Two"], "an empty one adds nothing")
            #expect(text.ended == 1, "and closes the field")
        }
    }

    /// An EditableText open in a borderless window off every screen, never ordered in, which says it
    /// takes the keys as the window in front does.
    @MainActor private final class HostedText {
        enum Key {
            case `return`, escape

            var event: (characters: String, code: UInt16) {
                switch self {
                case .return: ("\r", 0x24)
                case .escape: ("\u{1B}", 0x35)
                }
            }
        }

        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool { true }
            override var canBecomeKey: Bool { true }
        }

        private let window: NSWindow
        private let host: NSHostingView<AnyView>
        private(set) var kept: [String] = []
        /// refuses says a text cannot be kept.
        var refuses: Bool
        private(set) var ended = 0

        init(_ text: String, role: EditableTextRole, keepsEditing: Bool = false, refuses: Bool = false) async {
            self.refuses = refuses
            window = KeyWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnyView(EmptyView()))
            host.rootView = AnyView(
                EditableText(
                    text, placeholder: "Name", role: role, startsEditing: true, keepsEditing: keepsEditing,
                    // A window that goes with its test still keeps the text of its field.
                    onEnd: { [weak self] in self?.ended += 1 },
                    onCommit: { [weak self] typed in
                        if self?.refuses == true { throw CocoaError(.featureUnsupported) }
                        self?.kept.append(typed)
                    }))
            window.contentView = host
            await settle { self.editor != nil }
        }

        /// The text being edited, while a field has the focus.
        var editor: NSTextView? { window.firstResponder as? NSTextView }

        /// The field open, with the focus or not.
        var field: NSTextField? {
            func find(_ view: NSView) -> NSTextField? {
                (view as? NSTextField) ?? view.subviews.lazy.compactMap(find).first
            }
            return find(host)
        }

        func focus(_ field: NSTextField) { window.makeFirstResponder(field) }

        func type(_ text: String) async {
            editor.map { $0.insertText(text, replacementRange: $0.selectedRange()) }
            await settle()
        }

        func press(_ key: Key) async {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key.event.characters,
                charactersIgnoringModifiers: key.event.characters, isARepeat: false, keyCode: key.event.code)
            event.map(window.sendEvent)
            await settle()
        }

        func leave() async {
            window.makeFirstResponder(nil)
            await settle()
        }

        /// Shows another page in place of the one of the text.
        func removeFromPage() async {
            host.rootView = AnyView(EmptyView())
            await settle()
        }

        /// Lets the host lay out and apply what changed: a few passes, or as many as done takes.
        private func settle(until done: (() -> Bool)? = nil) async {
            for pass in 0..<200 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
                if pass >= 5, done?() ?? true { return }
            }
        }
    }
#endif
