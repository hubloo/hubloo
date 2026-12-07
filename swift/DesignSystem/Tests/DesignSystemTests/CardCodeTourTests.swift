import AppKit
import Testing

@testable import DesignSystem

/// The body of the code tour card: a step, its code with the numbers of its lines and its note, or
/// the list of the steps; the header that says the step and moves through the tour; and what
/// VoiceOver says of it.
@Suite struct CardCodeTourTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    /// A step of Go pointing at lines 12 to 14, with a line around them on each side.
    private let step = CodeTourCardContent.Step(
        title: "The registry finds the tool", path: "internal/agenttools/agenttools.go", startLine: 12, endLine: 14,
        note: "An unknown name returns UNKNOWN_TOOL.",
        lines: [
            "// Call runs the tool named name.",
            "func (r *registry) Call(name string) error {",
            "\tt, ok := r.byName[name]",
            "\treturn t.Call()",
            "}",
        ], firstLine: 11)

    private func tour(current: Int = 0, showsSteps: Bool = false) -> CodeTourCardContent {
        CodeTourCardContent(
            steps: [
                step,
                .init(
                    title: "The input is read", path: "internal/agenttools/input.go", startLine: 3, endLine: 3,
                    note: "Unknown fields are refused.", lines: ["a", "b", "c"], firstLine: 2),
                .init(
                    title: "The title is set", path: "Makefile", startLine: 1, endLine: 1, note: "", lines: ["all:"],
                    firstLine: 1),
            ], current: current, showsSteps: showsSteps)
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func color(of text: NSAttributedString, at location: Int) -> NSColor? {
        text.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor
    }

    private func fills(_ layout: RowLayout) -> [(frame: CGRect, color: NativeColor)] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item { (frame, color) } else { nil }
        }
    }

    @Test func aStepDrawsItsTitleItsPlaceItsCodeAndItsNote() throws {
        let layout = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [step]), width: width, locale: english)

        let title = try text("The registry finds the tool", in: layout)
        let place = try text("internal/agenttools/agenttools.go · lines 12–14", in: layout)
        let code = try text(step.lines.joined(separator: "\n"), in: layout)
        let note = try text("An unknown name returns UNKNOWN_TOOL.", in: layout)
        #expect(title.origin.y < place.origin.y && place.origin.y < code.origin.y && code.origin.y < note.origin.y)
        #expect(title.origin.x == 0 && place.origin.x == 0 && note.origin.x == 0)
        #expect(color(of: place.block.text, at: 0) == NativeColor.textSecondary.nsColor, "the place is grey")
        let font = code.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font?.isFixedPitch == true && code.block.isSelectable, "the code is monospaced and selectable")
        // The code sits in the one well of the card, the note under it.
        let wells = fills(layout).filter { $0.color == .fill }
        #expect(wells.count == 1)
        let well = try #require(wells.first?.frame)
        #expect(well.minY < code.origin.y && well.maxY >= code.origin.y + code.block.size.height)
        #expect(note.origin.y >= well.maxY)
        #expect(layout.height == note.origin.y + note.block.size.height)
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width }, "within its width")
        #expect(layout.hits.isEmpty, "a step has nothing to click")

        // The place gives way from the start of the path, keeping the file and the lines.
        let narrow = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [step]), width: 160, locale: english)
        let cut = try #require(narrow.texts.first { $0.block.text.string.hasSuffix("lines 12–14") })
        #expect(cut.block.size.height < 2 * NativeFont.style(.mono).boundingRectForFont.height, "on one line")
    }

    @Test func theNumbersOfTheLinesStandBesideThemAndABarMarksThoseThePointsAt() throws {
        let layout = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [step]), width: width, locale: english)

        let code = try text(step.lines.joined(separator: "\n"), in: layout)
        let numbers = try (11...15).map { try text(String($0), in: layout) }
        #expect(numbers.allSatisfy { !$0.block.isSelectable }, "a copy takes the code without its numbers")
        #expect(Set(numbers.map { $0.origin.x + $0.block.size.width }).count == 1, "aligned on their right")
        #expect(numbers.allSatisfy { $0.origin.x + $0.block.size.width < code.origin.x })
        let tops = numbers.map(\.origin.y)
        #expect(tops == tops.sorted() && Set(tops).count == 5, "one number per line, in order")
        #expect(abs(tops[0] - code.origin.y) < 0.5, "the first number on the first line")
        let colors = numbers.map { color(of: $0.block.text, at: 0) }
        let primary = NativeColor.textPrimary.nsColor
        let secondary = NativeColor.textSecondary.nsColor
        #expect(colors == [secondary, primary, primary, primary, secondary], "the lines pointed at stand out")
        // A bar between the numbers and the code runs from the first line pointed at to the last.
        let bar = try #require(fills(layout).first { $0.color == .textSecondary }?.frame)
        #expect(bar.minX > numbers[0].origin.x + numbers[0].block.size.width && bar.maxX < code.origin.x)
        #expect(abs(bar.minY - numbers[1].origin.y) < 0.5)
        #expect(abs(bar.maxY - numbers[4].origin.y) < 0.5, "it stops where the line after the last starts")
    }

    @Test func theLinesPointedAtTakeTheColorsOfTheirLanguageAndTheOthersAreGrey() throws {
        let layout = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [step]), width: width, locale: english)

        let code = try text(step.lines.joined(separator: "\n"), in: layout).block.text
        let string = code.string as NSString
        let keyword = string.range(of: "func")
        #expect(color(of: code, at: keyword.location) == NativeColor.syntax(.keyword).nsColor, "Go, by its extension")
        let around = string.range(of: "// Call")
        #expect(color(of: code, at: around.location) == NativeColor.textSecondary.nsColor)
        let after = string.range(of: "}", options: .backwards)
        #expect(color(of: code, at: after.location) == NativeColor.textSecondary.nsColor)

        let languages = ["a/b.GO", "Makefile", "x/Dockerfile", "notes", "src/app.tsx"].map {
            CodeTourCardContent.Step(
                title: "", path: $0, startLine: 1, endLine: 1, note: "", lines: [], firstLine: 1
            ).language
        }
        #expect(languages == ["go", "makefile", "dockerfile", "notes", "tsx"])
    }

    @Test func aLongLineWrapsUnderItselfAndTheNextNumberFollowsIt() throws {
        let long = CodeTourCardContent.Step(
            title: "Long", path: "a.go", startLine: 1, endLine: 2, note: "",
            lines: ["\t" + String(repeating: "word ", count: 40), "", "y"], firstLine: 1)

        let layout = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [long]), width: 300, locale: english)

        let lineHeight = NativeFont.style(.mono).boundingRectForFont.height
        let tops = try ["1", "2", "3"].map { try text($0, in: layout).origin.y }
        #expect(tops[1] - tops[0] > lineHeight * 2, "the first line wraps over several")
        #expect(tops[2] > tops[1], "an empty line keeps its number")
        let code = try #require(layout.texts.first { $0.block.isSelectable && $0.block.text.string.hasSuffix("y") })
        #expect(code.origin.x + code.block.size.width <= 300)
        // Its rest wraps past its own indentation, the tab and two columns more.
        let words = (0..<40).compactMap { code.block.rects(for: NSRange(location: 1 + 5 * $0, length: 1)).first }
        let first = try #require(words.first)
        let rest = try #require(words.first { $0.minY > first.minY }, "the word that starts the second line")
        #expect(rest.minX > first.minX + 1 && rest.minX < first.minX * 2)
    }

    @Test func theListShowsAStepPerLineAndGoesToIt() throws {
        let layout = ConversationLayouts.codeTourBody(tour(current: 1, showsSteps: true), width: width, locale: english)

        #expect(!layout.texts.contains { $0.block.text.string.contains("func") }, "the list stands in the step's place")
        let titles = try ["The registry finds the tool", "The input is read", "The title is set"].map {
            try text($0, in: layout)
        }
        #expect(titles.map(\.origin.y) == titles.map(\.origin.y).sorted())
        let files = try ["agenttools.go", "input.go", "Makefile"].map { try text($0, in: layout) }
        #expect(Set(files.map { $0.origin.x + $0.block.size.width }).count == 1, "the files end on the right")
        let weights = titles.map { title -> CGFloat in
            let font = title.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            let traits = font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
            return traits?[.weight] as? CGFloat ?? 0
        }
        #expect(weights[1] > weights[0] && weights[0] == weights[2], "the current step in bold")
        #expect(layout.texts.allSatisfy { !$0.block.isSelectable }, "the lines are buttons")
        #expect(layout.hits.map(\.action) == (0..<3).map { .command(CodeTourCommand.step($0)) })
        #expect(layout.hits.allSatisfy { $0.hoverFill == .fill })
        #expect(layout.hits[1].label == "2, The input is read, input.go, current step")
        #expect(layout.hits[0].label == "1, The registry finds the tool, agenttools.go")
        for (hit, title) in zip(layout.hits, titles) {
            #expect(hit.frame.minY <= title.origin.y && hit.frame.maxY >= title.origin.y + title.block.size.height)
        }
        #expect(layout.spokenText == layout.hits.map(\.label).joined(separator: "\n"))

        let inFrench = ConversationLayouts.codeTourBody(
            tour(current: 1, showsSteps: true), width: width, locale: french)
        #expect(inFrench.hits[1].label == "2, The input is read, input.go, étape en cours")
    }

    @Test func theHeaderSaysTheStepAndItsArrowsMoveThroughTheTour() {
        let content = tour(current: 2)

        #expect(!tour(current: 0).hasPrevious && tour(current: 0).hasNext, "the first step")
        #expect(tour(current: 1).hasPrevious && tour(current: 1).hasNext)
        #expect(content.hasPrevious && !content.hasNext, "the last step")
        #expect(ConversationLayouts.codeTourTag(content, locale: english) == "Step 3 of 3")
        #expect(ConversationLayouts.codeTourTag(content, locale: french) == "Étape 3 sur 3")
        let buttons = ConversationLayouts.codeTourButtons(content, locale: english)
        let commands = [CodeTourCommand.toggleSteps, CodeTourCommand.previous, CodeTourCommand.next]
        #expect(buttons.map(\.command) == commands)
        #expect(buttons.map(\.symbol) == [.plan, .chevronLeft, .chevronRight])
        #expect(buttons.map(\.label) == ["Show the steps", "Previous step", "Next step"])
        #expect(buttons.map(\.isEnabled) == [true, true, false], "the last step has no next")
        let first = ConversationLayouts.codeTourButtons(tour(current: 0), locale: english)
        #expect(first.map(\.isEnabled) == [true, false, true], "the first step has none before")
        let middle = ConversationLayouts.codeTourButtons(tour(current: 1), locale: english)
        #expect(middle.map(\.isEnabled) == [true, true, true])
        let translated = ConversationLayouts.codeTourButtons(tour(showsSteps: true), locale: french)
        #expect(translated.map(\.label) == ["Masquer les étapes", "Étape précédente", "Étape suivante"])
        let hide = ConversationLayouts.codeTourButtons(tour(showsSteps: true), locale: english).first
        #expect(hide?.label == "Hide the steps")

        // A tour of one step has nowhere to go.
        let single = CodeTourCardContent(steps: [step])
        #expect(ConversationLayouts.codeTourTag(single, locale: english) == nil)
        #expect(ConversationLayouts.codeTourButtons(single, locale: english).isEmpty)

        // On the card, the buttons are icons of its header, the tag after its title.
        let header = CardHeader(
            symbol: .codeTour, title: "How a tool is called",
            tag: ConversationLayouts.codeTourTag(content, locale: english), trailing: buttons)
        let card = ConversationLayouts.card(
            header: header, state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: 512,
            locale: english
        ) { ConversationLayouts.codeTourBody(content, width: $0, locale: english) }
        #expect(card.hits.map(\.action) == [.command(CodeTourCommand.toggleSteps), .command(CodeTourCommand.previous)])
        #expect(card.spokenText.hasPrefix("How a tool is called, Step 3 of 3\nThe title is set, Makefile, line 1"))
    }

    @Test func theCommandsOfTheTourAreThoseOfACard() {
        let commands = [
            CodeTourCommand.next, CodeTourCommand.previous, CodeTourCommand.toggleSteps, CodeTourCommand.fold,
            CodeTourCommand.step(4), CodeTourCommand.open(4),
        ]

        #expect(commands.allSatisfy { $0.hasPrefix("card/") })
        #expect(Set(commands).count == commands.count)
        #expect(CodeTourCommand.stepIndex(of: CodeTourCommand.step(4)) == 4)
        #expect(CodeTourCommand.stepIndex(of: CodeTourCommand.next) == nil)
        #expect(CodeTourCommand.stepIndex(of: CodeTourCommand.open(4)) == nil)
        #expect(CodeTourCommand.stepIndex(of: "card/code-tour/step/x") == nil)
        #expect(CodeTourCommand.openIndex(of: CodeTourCommand.open(4)) == 4)
        #expect(CodeTourCommand.openIndex(of: CodeTourCommand.step(4)) == nil)
    }

    @Test func theCurrentStepStaysWithinTheTour() {
        #expect(tour(current: 9).current == 2)
        #expect(tour(current: -1).current == 0)
        #expect(CodeTourCardContent(steps: [], current: 3).current == 0)
        let empty = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: []), width: width, locale: english)
        #expect(empty.height == 0 && empty.items.isEmpty)
    }

    @Test func aStepSaysWhereItPointsAndTheLinesItPointsAt() {
        let spoken = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [step]), width: width, locale: english
        ).spokenText
        let inFrench = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [step]), width: width, locale: french
        ).spokenText

        #expect(
            spoken.components(separatedBy: "\n") == [
                "The registry finds the tool, internal/agenttools/agenttools.go, lines 12 to 14",
                "func (r *registry) Call(name string) error {",
                "\tt, ok := r.byName[name]",
                "\treturn t.Call()",
                "An unknown name returns UNKNOWN_TOOL.",
            ])
        #expect(inFrench.hasPrefix("The registry finds the tool, internal/agenttools/agenttools.go, lignes 12 à 14\n"))
        let place = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [step]), width: width, locale: french)
            .texts.map(\.block.text.string)
        #expect(place.contains("internal/agenttools/agenttools.go · lignes 12–14"))
        let one = ConversationLayouts.codeTourBody(tour(current: 1), width: width, locale: french)
        #expect(one.texts.map(\.block.text.string).contains("internal/agenttools/input.go · ligne 3"))
        #expect(one.spokenText.hasPrefix("The input is read, internal/agenttools/input.go, ligne 3\nb\n"))
    }
}

/// A long step folded under its first lines, and a path that opens its file.
extension CardCodeTourTests {
    @Test func aLongStepFoldsUnderItsFirstLines() throws {
        let numbered = (1...34).map { "line \($0)" }
        let long = CodeTourCardContent.Step(
            title: "Long", path: "a.go", startLine: 3, endLine: 32, note: "What it does.", lines: numbered,
            firstLine: 1)

        let folded = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [long]), width: width, locale: english)

        let shown = numbered.prefix(20).joined(separator: "\n")
        let code = try text(shown, in: folded)
        #expect(folded.texts.contains { $0.block.text.string == "20" })
        #expect(!folded.texts.contains { $0.block.text.string == "21" }, "the first 20 lines alone")
        let fold = try #require(folded.hits.first)
        #expect(folded.hits.count == 1)
        #expect(fold.action == .command(CodeTourCommand.fold) && fold.label == "Show all 34 lines")
        #expect(fold.isExpanded == false)
        let well = try #require(fills(folded).first { $0.color == .fill }?.frame)
        #expect(well.maxY >= code.origin.y + code.block.size.height && fold.frame.minY >= well.maxY)
        let note = try text("What it does.", in: folded)
        #expect(note.origin.y >= fold.frame.maxY, "the note under the fold")
        #expect(!folded.spokenText.contains("line 21"), "VoiceOver reads the lines drawn")

        let open = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [long], showsAllLines: true), width: width, locale: english)
        _ = try text(numbered.joined(separator: "\n"), in: open)
        #expect(open.texts.contains { $0.block.text.string == "34" })
        #expect(open.hits.first?.label == "Show less" && open.hits.first?.isExpanded == true)
        #expect(open.height > folded.height)

        let inFrench = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [long]), width: width, locale: french)
        #expect(inFrench.hits.first?.label.contains("34") == true)
        // A step of 20 lines shows them all, without a fold.
        let twenty = CodeTourCardContent.Step(
            title: "Twenty", path: "a.go", startLine: 1, endLine: 1, note: "", lines: Array(numbered.prefix(20)),
            firstLine: 1)
        let whole = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [twenty]), width: width, locale: english)
        #expect(whole.hits.isEmpty)
    }

    @Test func aPathThatOpensItsFileIsALink() throws {
        var local = step
        local.opensFile = true

        let layout = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [step, local], current: 1), width: width, locale: english)

        let place = try text("internal/agenttools/agenttools.go · lines 12–14", in: layout)
        #expect(color(of: place.block.text, at: 0) == NativeColor.accentText.nsColor, "the color of a link")
        let suffix = (place.block.text.string as NSString).range(of: " · ")
        #expect(color(of: place.block.text, at: suffix.location + 1) == NativeColor.textSecondary.nsColor)
        let hit = try #require(layout.hits.first)
        #expect(layout.hits.count == 1)
        #expect(hit.action == .command(CodeTourCommand.open(1)), "the file of its own step")
        #expect(hit.label == "Open agenttools.go" && hit.hoverFill == nil)
        let lines = try #require(place.block.rects(for: suffix).first)
        #expect(hit.frame.minX == 0 && abs(hit.frame.maxX - lines.minX) < 1, "the path alone")
        #expect(hit.frame.minY == place.origin.y && hit.frame.height == place.block.size.height)

        let inFrench = ConversationLayouts.codeTourBody(
            CodeTourCardContent(steps: [local]), width: width, locale: french)
        #expect(inFrench.hits.first?.label == "Ouvrir agenttools.go")
        // Cut from its start, the path keeps its click on what shows of it.
        let narrow = ConversationLayouts.codeTourBody(CodeTourCardContent(steps: [local]), width: 160, locale: english)
        let cut = try #require(narrow.texts.first { $0.block.text.string.hasSuffix("lines 12–14") })
        let narrowHit = try #require(narrow.hits.first)
        #expect(narrowHit.frame.width > 0 && narrowHit.frame.maxX < cut.block.usedWidth)
    }
}
