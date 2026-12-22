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
        func opensOnItsTextSelectedAndKeepsWhatReturnEnds(role: EditableTextRole) throws {
            let text = HostedText("New task", role: role)
            let editor = try #require(text.editor)
            #expect(editor.string == "New task")
            #expect(editor.selectedRange() == NSRange(location: 0, length: 8), "typing replaces the name")

            text.type(" Share a ride ")
            text.press(.return)

            #expect(text.kept == ["Share a ride"], "trimmed, and once")
            #expect(text.ended == 1)
            #expect(text.editor == nil, "the field closed")
        }

        @Test func leavingTheFieldKeepsTheText() throws {
            let text = HostedText("Share", role: .text)
            try #require(text.editor != nil)
            text.type("Share a ride")
            text.leave()
            #expect(text.kept == ["Share a ride"])
            #expect(text.ended == 1)
        }

        @Test(arguments: [EditableTextRole.title, .text])
        func escapeGivesTheTextUp(role: EditableTextRole) throws {
            let text = HostedText("Share", role: role)
            try #require(text.editor != nil)
            text.type("Never kept")
            text.press(.escape)
            #expect(text.kept.isEmpty)
            #expect(text.ended == 1)
            #expect(text.editor == nil)
        }

        @Test func aTextLeftAsItWasIsNotSent() throws {
            let text = HostedText("Share", role: .title)
            try #require(text.editor != nil)
            text.press(.return)
            #expect(text.kept.isEmpty)
            #expect(text.ended == 1)
        }

        @Test func aListThatGrowsTakesOneTextAfterTheOther() throws {
            let text = HostedText("", role: .text, keepsEditing: true)
            try #require(text.editor != nil)
            text.type("One")
            text.press(.return)
            #expect(text.editor?.string.isEmpty == true, "the field stays open, empty")
            text.type("Two")
            text.press(.return)
            #expect(text.kept == ["One", "Two"])
            text.press(.return)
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
        private(set) var ended = 0

        init(_ text: String, role: EditableTextRole, keepsEditing: Bool = false) {
            window = KeyWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnyView(EmptyView()))
            host.rootView = AnyView(
                EditableText(
                    text, placeholder: "Name", role: role, startsEditing: true, keepsEditing: keepsEditing,
                    onEnd: { [unowned self] in ended += 1 }, onCommit: { [unowned self] in kept.append($0) }))
            window.contentView = host
            settle { self.editor != nil }
        }

        /// The text being edited, while a field has the focus.
        var editor: NSTextView? { window.firstResponder as? NSTextView }

        func type(_ text: String) {
            editor.map { $0.insertText(text, replacementRange: $0.selectedRange()) }
            settle()
        }

        func press(_ key: Key) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key.event.characters,
                charactersIgnoringModifiers: key.event.characters, isARepeat: false, keyCode: key.event.code)
            event.map(window.sendEvent)
            settle()
        }

        func leave() {
            window.makeFirstResponder(nil)
            settle()
        }

        /// Lets the host lay out and apply what changed: a few passes, or as many as done takes.
        private func settle(until done: (() -> Bool)? = nil) {
            for pass in 0..<200 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: .now.addingTimeInterval(0.01))
                if pass >= 5, done?() ?? true { return }
            }
        }
    }
#endif
