#if canImport(AppKit)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// The field of a search: what it tells its screen, and what a key costs the views around it.
    @MainActor
    @Suite struct SearchFieldTests {
        @Test func aKeyLaysOutNoViewOfSwiftUI() throws {
            let search = HostedSearch()
            try search.focus()
            try search.type("m")
            search.host.layouts = 0

            try search.type("iddleware")

            #expect(search.texts.last == "middleware")
            #expect(search.texts.count == 10, "each key tells the screen")
            #expect(search.host.layouts == 0, "the window around the field is laid out \(search.host.layouts) times")
        }

        @Test func theFieldIsEditedByAnEditorOfItsOwn() throws {
            let search = HostedSearch()
            try search.focus()
            let editor = try #require(search.window.firstResponder as? NSTextView)
            #expect(editor.isFieldEditor)
            #expect(editor.delegate === search.field)
            #expect(editor.textLayoutManager == nil, "TextKit 2 adds a view at each key, which SwiftUI lays out")
            #expect(editor !== search.window.fieldEditor(false, for: nil))
            #expect(!editor.isAutomaticSpellingCorrectionEnabled, "a search corrects nothing")
        }

        @Test func theScreenTakesReturnAndTheVerticalArrows() throws {
            let search = HostedSearch(takes: [.submit, .downArrow])
            try search.focus()

            #expect(try search.press(#selector(NSResponder.insertNewline(_:))))
            #expect(try search.press(#selector(NSResponder.moveDown(_:))))
            #expect(try !search.press(#selector(NSResponder.moveUp(_:))), "the screen leaves ↑ to the text")
            #expect(try !search.press(#selector(NSResponder.moveLeft(_:))))
            #expect(search.keys == [.submit, .downArrow, .upArrow])
        }

        @Test func escapeGoesToTheViewsAroundTheField() throws {
            let search = HostedSearch()
            try search.focus()

            #expect(try search.press(#selector(NSResponder.cancelOperation(_:))), "the text shows no completions")
            #expect(search.window.cancels == 1)
        }

        @Test func theFieldTakesTheFocusItIsGivenAndSaysWhenItLeaves() throws {
            let search = HostedSearch()
            #expect(search.window.firstResponder !== search.editor)

            search.screen.isFocused = true
            search.render()
            #expect((search.window.firstResponder as? NSTextView)?.delegate === search.field)

            search.window.makeFirstResponder(nil)
            search.render()
            #expect(!search.screen.isFocused)
        }

        @Test func clearingEmptiesTheFieldAsAKeyDoes() {
            let field = SearchTextField()
            let model = SearchFieldModel(hasText: true)
            model.field = field
            let recorder = TextRecorder()
            field.delegate = recorder
            field.stringValue = "auth"

            model.clear()

            #expect(field.stringValue.isEmpty)
            #expect(recorder.texts == [""])
        }

        @Test func clearingTheFieldBeingEditedMayBeUndone() throws {
            let window = CancelWindow()
            let field = SearchTextField()
            window.contentView = field
            let model = SearchFieldModel(hasText: true)
            model.field = field
            let recorder = TextRecorder()
            field.delegate = recorder
            window.makeFirstResponder(field)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("auth", replacementRange: NSRange(location: NSNotFound, length: 0))

            model.clear()

            #expect(editor.string.isEmpty)
            #expect(recorder.texts == ["auth", ""])
            #expect(editor.undoManager?.canUndo == true)
        }

        @Test func theButtonShowsAsTheFirstCharacterComesAndHidesAsTheLastGoes() {
            let model = SearchFieldModel(hasText: false)
            model.textChanged("a")
            #expect(model.hasText)
            model.textChanged("au")
            #expect(model.hasText)
            model.textChanged("")
            #expect(!model.hasText)
        }
    }

    /// A SearchField hosted in a borderless window off every screen, never ordered in, which counts
    /// what the field tells it.
    @MainActor private final class HostedSearch {
        let window = CancelWindow()
        let host = CountingHost(rootView: AnyView(EmptyView()))
        private(set) var texts: [String] = []
        private(set) var keys: [SearchFieldKey] = []
        /// Whether the screen gives the field the focus, which the field sets as it takes it or
        /// leaves it.
        let screen = FocusBox()

        init(takes taken: Set<SearchFieldKey> = []) {
            @Bindable var screen = screen
            host.rootView = AnyView(
                SearchField(
                    "Search", isFocused: $screen.isFocused,
                    onKey: { [unowned self] key in
                        keys.append(key)
                        return taken.contains(key)
                    },
                    onChange: { [unowned self] in texts.append($0) }
                )
                .frame(width: 280))
            window.contentView = host
            render()
        }

        /// The field of the text.
        var field: SearchTextField? {
            func find(_ view: NSView) -> SearchTextField? {
                if let field = view as? SearchTextField { return field }
                return view.subviews.lazy.compactMap(find).first
            }
            return find(host)
        }

        /// The editor of the field, while it has the focus.
        var editor: NSTextView? {
            field?.currentEditor() as? NSTextView
        }

        /// Puts the caret in the field.
        func focus() throws {
            let field = try #require(field)
            window.makeFirstResponder(field)
            render()
            _ = try #require(editor)
        }

        /// Types text key by key, as the keyboard does, drawing a frame after each.
        func type(_ text: String) throws {
            let editor = try #require(editor)
            for character in text {
                editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                render()
            }
        }

        /// Sends the field the command of a key, as its editor does; returns whether it took it.
        func press(_ command: Selector) throws -> Bool {
            let field = try #require(field)
            let editor = try #require(editor)
            let taken = field.delegate?.control?(field, textView: editor, doCommandBy: command) ?? false
            render()
            return taken
        }

        /// Runs the main thread and draws, as a frame of the display does.
        func render() {
            for _ in 0..<3 {
                RunLoop.main.run(until: .now.addingTimeInterval(0.005))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
            }
        }
    }

    /// FocusBox holds whether a screen gives its field the focus.
    @MainActor @Observable private final class FocusBox {
        var isFocused = false
    }

    /// CountingHost counts the times it lays out its views.
    private final class CountingHost: NSHostingView<AnyView> {
        var layouts = 0

        override func layout() {
            layouts += 1
            super.layout()
        }
    }

    /// CancelWindow is a window off every screen, never ordered in, which counts the Escapes that
    /// reach it.
    @MainActor private final class CancelWindow: NSWindow {
        private(set) var cancels = 0

        init() {
            super.init(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 320, height: 80), styleMask: [.borderless],
                backing: .buffered, defer: false)
            isReleasedWhenClosed = false
        }

        override func cancelOperation(_ sender: Any?) {
            cancels += 1
        }
    }

    /// TextRecorder records the text a field tells its delegate.
    @MainActor private final class TextRecorder: NSObject, NSTextFieldDelegate {
        private(set) var texts: [String] = []

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            texts.append(field.stringValue)
        }
    }
#endif
