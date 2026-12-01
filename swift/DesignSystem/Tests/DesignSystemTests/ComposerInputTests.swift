#if canImport(AppKit)
    import AppKit
    import Testing

    @testable import DesignSystem

    /// The keys the text of the composer hands its owner, and the height it grows to.
    @MainActor
    @Suite struct ComposerInputTests {
        @Test func returnSendsUnlessShiftOrOptionBreaksTheLine() {
            let newline = #selector(NSResponder.insertNewline(_:))
            #expect(ComposerKey.key(for: newline, modifiers: []) == .submit)
            #expect(ComposerKey.key(for: newline, modifiers: [.command]) == .submit)
            #expect(ComposerKey.key(for: newline, modifiers: [.shift]) == nil)
            #expect(ComposerKey.key(for: newline, modifiers: [.option]) == nil)
            #expect(
                ComposerKey.key(for: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), modifiers: []) == nil)
        }

        @Test func escapeTheVerticalArrowsAndShiftTabGoToTheOwner() {
            #expect(ComposerKey.key(for: #selector(NSResponder.cancelOperation(_:)), modifiers: []) == .escape)
            #expect(ComposerKey.key(for: #selector(NSResponder.moveUp(_:)), modifiers: []) == .upArrow)
            #expect(ComposerKey.key(for: #selector(NSResponder.moveDown(_:)), modifiers: []) == .downArrow)
            #expect(ComposerKey.key(for: #selector(NSResponder.insertBacktab(_:)), modifiers: [.shift]) == .backtab)
            #expect(ComposerKey.key(for: #selector(NSResponder.moveLeft(_:)), modifiers: []) == nil)
            #expect(ComposerKey.key(for: #selector(NSResponder.insertText(_:)), modifiers: []) == nil)
        }

        @Test func theHeightGoesFromOneLineToTwelve() {
            #expect(ComposerInputMetrics.height(content: 0, lineHeight: 16) == 16)
            #expect(ComposerInputMetrics.height(content: 48, lineHeight: 16) == 48)
            #expect(ComposerInputMetrics.height(content: 5_000, lineHeight: 16) == CGFloat(16 * 12))
        }

        @Test func theFieldGrowsWithItsLinesThenScrolls() {
            let view = InputScrollView()
            let lineHeight = view.textView.lineHeight
            #expect(view.height(forWidth: 400) == lineHeight)

            view.textView.string = "un\ndeux\ntrois"
            view.textDidChange()
            #expect(view.height(forWidth: 400) == lineHeight * 3)

            view.textView.string = (1...500).map { "ligne \($0)" }.joined(separator: "\n")
            view.textDidChange()
            #expect(view.height(forWidth: 400) == lineHeight * CGFloat(ComposerInputMetrics.maxLines))
        }

        @Test func voiceOverNamesTheFieldAndReadsItsPlaceholder() {
            let textView = InputTextView()
            textView.apply(InputStyle(placeholder: "Écris un message…", text: .black, hint: .gray))
            #expect(textView.accessibilityLabel() == "Message")
            #expect(textView.accessibilityPlaceholderValue() == "Écris un message…")

            textView.apply(InputStyle(placeholder: "Que changer ?", text: .black, hint: .gray))
            #expect(textView.accessibilityPlaceholderValue() == "Que changer ?")
        }

        @Test func aKeptPasteTakesThePlaceOfTheSelection() {
            let field = Field(keeps: true)
            defer { field.pasteboard.releaseGlobally() }
            field.view.textView.string = "garde ceci enlève cela"
            field.view.textView.setSelectedRange(NSRange(location: 11, length: 11))
            field.view.textView.paste(nil)
            #expect(field.offered == ["un long texte"])
            #expect(field.view.textView.string == "garde ceci ")
        }

        @Test func aPasteTheOwnerLeavesGoesInTheText() {
            let field = Field(keeps: false)
            defer { field.pasteboard.releaseGlobally() }
            field.view.textView.string = "avant "
            field.view.textView.setSelectedRange(NSRange(location: 6, length: 0))
            field.view.textView.paste(nil)
            #expect(field.offered == ["un long texte"])
            #expect(field.view.textView.string == "avant un long texte")
        }

        @Test func aTextDroppedFromElsewhereIsOfferedAsAPaste() {
            let field = Field(keeps: true)
            defer { field.pasteboard.releaseGlobally() }
            let textView = field.view.textView
            #expect(!textView.offerDrop(from: field.pasteboard, source: textView), "a move within the text stays")
            #expect(field.offered.isEmpty)
            #expect(field.view.textView.offerDrop(from: field.pasteboard, source: nil))
            #expect(field.offered == ["un long texte"])
        }

        /// A field whose owner keeps, or not, the texts offered to it, and a pasteboard holding one.
        @MainActor
        final class Field {
            let view = InputScrollView()
            let coordinator = ComposerInput.Coordinator()
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
            /// The texts the owner was offered.
            var offered: [String] = []

            init(keeps: Bool) {
                coordinator.owner = ComposerInput(
                    "", text: .constant(""), isFocused: .constant(false),
                    onPaste: { [unowned self] string in
                        offered.append(string)
                        return keeps
                    })
                coordinator.view = view
                view.textView.input = coordinator
                view.textView.delegate = coordinator
                pasteboard.clearContents()
                pasteboard.setString("un long texte", forType: .string)
                view.textView.pasteboard = pasteboard
            }
        }

        @Test func aLongLineWrapsAtTheWidth() {
            let view = InputScrollView()
            view.textView.string = String(repeating: "mot ", count: 40)
            view.textDidChange()
            #expect(view.height(forWidth: 2_000) == view.textView.lineHeight)
            #expect(view.height(forWidth: 100) > view.textView.lineHeight)
        }
    }
#endif
