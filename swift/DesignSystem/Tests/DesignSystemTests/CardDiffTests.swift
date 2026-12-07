import AppKit
import Testing

@testable import DesignSystem

/// The body of the diff card: each excerpt its path, its lines in a well as a file card draws them
/// and its note; the size of the whole change in the tag; and what VoiceOver says of it.
@Suite struct CardDiffTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private typealias Line = DiffCardContent.Line

    /// A change of a file in two parts, a gap between them.
    private let idle = DiffCardContent.Excerpt(
        path: "internal/executor/idle.go", added: 4, removed: 2,
        lines: [
            Line(kind: .context, text: "func (w *watcher) arm(s Session) {", oldNumber: 40, newNumber: 40),
            Line(kind: .removal, text: "\tdeadline := s.CreatedAt.Add(cacheTTL)", oldNumber: 41),
            Line(kind: .addition, text: "\tdeadline := s.LastTurnEndedAt.Add(cacheTTL)", newNumber: 41),
            .gap,
            Line(kind: .removal, text: "\t\tdelete(w.timers, id)", oldNumber: 92),
            Line(kind: .context, text: "\t}", oldNumber: 93, newNumber: 95),
        ],
        note: "  The deadline starts at the end of the last turn.  ")

    /// A new file of two lines, without a note.
    private let compact = DiffCardContent.Excerpt(
        path: "apps/runner/src/compact.ts", status: .added, added: 2, removed: 0,
        lines: [
            Line(kind: .addition, text: "const compactable = true;", newNumber: 1),
            Line(kind: .addition, text: "send(compactable);", newNumber: 2),
        ])

    private var content: DiffCardContent {
        DiffCardContent(excerpts: [idle, compact], changedFiles: 14, added: 186, removed: 41)
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func color(of text: (block: TextBlock, origin: CGPoint)) -> NSColor? {
        text.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    /// The fills of a layout of a color, from the top.
    private func fills(_ color: NativeColor, in layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let fill) = item, fill == color { frame } else { nil }
        }.sorted { $0.minY < $1.minY }
    }

    /// The text of the lines of the excerpt at index, and of its gutter.
    private func well(_ index: Int, in layout: RowLayout) -> (lines: TextBlock, numbers: TextBlock) {
        let texts = layout.texts.filter { $0.block.text.string.contains("\n") }.sorted { $0.origin.y < $1.origin.y }
        let numbers = texts.filter { !$0.block.isSelectable }
        let lines = texts.filter(\.block.isSelectable)
        return (lines[index].block, numbers[index].block)
    }

    @Test func anExcerptDrawsItsPathItsLinesInAWellAndItsNote() throws {
        let layout = ConversationLayouts.diffBody(content, width: width, locale: english)

        // The path in the monospaced style, the counts of the file at the end in their colors.
        let path = try text("internal/executor/idle.go", in: layout)
        let font = path.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font?.isFixedPitch == true)
        #expect(path.origin.x == 0)
        let added = try text("+4", in: layout)
        let removed = try text("\(Format.minus)2", in: layout)
        #expect(color(of: added) == NativeColor.addition.nsColor)
        #expect(color(of: removed) == NativeColor.removal.nsColor)
        #expect(abs(removed.origin.x + removed.block.size.width - width) < 1, "the counts end at the edge")
        #expect(added.origin.x < removed.origin.x)
        // A new file says so in grey after its path, and counts no removed line.
        let new = try text("new", in: layout)
        let compactPath = try text("apps/runner/src/compact.ts", in: layout)
        #expect(new.origin.x > compactPath.origin.x + compactPath.block.size.width)
        #expect(color(of: new) == NativeColor.textSecondary.nsColor)
        #expect(!layout.texts.contains { $0.block.text.string == "\(Format.minus)0" }, "no zero counter")
        #expect(!layout.texts.contains { $0.block.text.string == "modified" }, "a file modified says nothing")

        // The wells, one an excerpt, as wide as the body, under their path.
        let wells = fills(.fill, in: layout)
        #expect(wells.count == 2)
        #expect(wells.allSatisfy { $0.minX == 0 && abs($0.width - width) < 0.5 })
        #expect(wells[0].minY >= path.origin.y + path.block.size.height)
        // The rows of the lines added and removed, from one edge of the well to the other.
        let additions = fills(.additionBackground, in: layout)
        let removals = fills(.removalBackground, in: layout)
        #expect(additions.count == 3 && removals.count == 2)
        #expect((additions + removals).allSatisfy { $0.minX == wells[0].minX && $0.width == wells[0].width })
        #expect(removals[0].maxY == additions[0].minY, "the line removed, then the line that replaces it")
        #expect(wells[0].contains(removals[1]) && wells[1].contains(additions[2]))

        // The numbers in a grey gutter, the gap marked in it, the lines with their signs.
        let first = well(0, in: layout)
        #expect(first.numbers.text.string == "40\n41\n41\n\u{22EF}\n92\n95")
        #expect(first.lines.text.string.hasPrefix("  func (w *watcher) arm(s Session) {\n\(Format.minus) \tdeadline"))
        let grey = first.numbers.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)

        // The note, trimmed, under the well, then the next excerpt.
        let note = try text("The deadline starts at the end of the last turn.", in: layout)
        #expect(note.origin.x == 0 && note.origin.y >= wells[0].maxY)
        #expect(compactPath.origin.y > note.origin.y + note.block.size.height)
        #expect(color(of: note) == NativeColor.textPrimary.nsColor)

        #expect(layout.height >= wells[1].maxY)
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width + 0.5 }, "within its width")
    }

    @Test func aCopyTakesTheSignsAsAUnifiedDiff() {
        let layout = ConversationLayouts.diffBody(content, width: width, locale: english)

        let lines = well(0, in: layout).lines.text
        var copied: [String] = []
        let all = NSRange(location: 0, length: lines.length)
        lines.enumerateAttribute(SelectionText.copiedAs, in: all) { value, _, _ in
            if let value = value as? String { copied.append(value) }
        }
        #expect(copied == [" ", "-", "+", "-", " "], "every line but the gap")
    }

    @Test func aLongPathIsCutAtItsHeadAndALongFileWidensItsGutter() throws {
        let deep = DiffCardContent.Excerpt(
            path: String(repeating: "deep/", count: 40) + "file.go", added: 1, removed: 0,
            lines: [Line(kind: .addition, text: "x", newNumber: 12_345)])
        let short = DiffCardContent.Excerpt(
            path: "a.go", added: 1, removed: 0, lines: [Line(kind: .addition, text: "x", newNumber: 7)])

        let long = ConversationLayouts.diffBody(
            DiffCardContent(excerpts: [deep], changedFiles: 1, added: 1, removed: 0), width: width, locale: english)
        let small = ConversationLayouts.diffBody(
            DiffCardContent(excerpts: [short], changedFiles: 1, added: 1, removed: 0), width: width, locale: english)

        let path = try #require(long.texts.first { $0.block.text.string.hasSuffix("file.go") })
        #expect(path.block.size.height < 30, "on one line")
        let added = try text("+1", in: long)
        #expect(path.origin.x + path.block.size.width < added.origin.x)
        let longLine = try text("+ x", in: long)
        let shortLine = try text("+ x", in: small)
        #expect(longLine.origin.x > shortLine.origin.x, "the gutter grows for 12345")
        let number = try text("12345", in: long)
        #expect(number.origin.x + number.block.size.width < longLine.origin.x, "a number is never cut")
    }

    @Test func theTagCountsTheWholeChange() {
        #expect(ConversationLayouts.diffTag(content, locale: english) == "14 files, +186 \(Format.minus)41")
        #expect(ConversationLayouts.diffTag(content, locale: french) == "14 fichiers, +186 \(Format.minus)41")

        let one = DiffCardContent(excerpts: [compact], changedFiles: 1, added: 2, removed: 0)
        #expect(ConversationLayouts.diffTag(one, locale: english) == "1 file, +2", "no zero counter")
        #expect(ConversationLayouts.diffTag(one, locale: french) == "1 fichier, +2")

        let binary = DiffCardContent(excerpts: [compact], changedFiles: 3, added: 0, removed: 0)
        #expect(ConversationLayouts.diffTag(binary, locale: english) == "3 files")

        let cut = DiffCardContent(excerpts: [compact], changedFiles: 500, added: 900, removed: 0, isTruncated: true)
        #expect(ConversationLayouts.diffTag(cut, locale: english) == "500+ files, +900")
        #expect(ConversationLayouts.diffTag(cut, locale: french) == "500+ fichiers, +900")

        let none = DiffCardContent(excerpts: [compact], changedFiles: 0, added: 0, removed: 0)
        #expect(ConversationLayouts.diffTag(none, locale: english) == nil)
    }

    @Test func aChangeListedInPartSaysSoAtItsEnd() throws {
        var cut = content
        cut.isTruncated = true

        let inEnglish = ConversationLayouts.diffBody(cut, width: width, locale: english)
        let inFrench = ConversationLayouts.diffBody(cut, width: width, locale: french)
        let whole = ConversationLayouts.diffBody(content, width: width, locale: english)

        let said = "The change holds more files than git lists: the counts cover the files listed."
        let translated =
            "Le changement compte plus de fichiers que git n’en liste : les totaux ne couvrent que ceux listés."
        let line = try text(said, in: inEnglish)
        #expect(color(of: line) == NativeColor.textSecondary.nsColor)
        let lowest = inEnglish.texts.map { $0.origin.y }.max() ?? 0
        #expect(line.origin.y == lowest, "the last line of the body")
        #expect(abs(inEnglish.height - (line.origin.y + line.block.size.height)) < 0.5)
        #expect(inFrench.texts.contains { $0.block.text.string == translated })
        #expect(!whole.texts.contains { $0.block.text.string.hasPrefix("The change holds") })
        #expect(inEnglish.spokenText.hasSuffix("\n" + line.block.text.string))
    }

    @Test func aDiffSaysEachLineAndWhetherItIsAddedOrRemoved() {
        let inEnglish = ConversationLayouts.diffBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.diffBody(content, width: width, locale: french).spokenText

        #expect(
            inEnglish.components(separatedBy: "\n") == [
                AccessibilityText.file(
                    path: "internal/executor/idle.go", tag: nil, added: 4, removed: 2, locale: english),
                "line 40, func (w *watcher) arm(s Session) {",
                "line 41, removed, \tdeadline := s.CreatedAt.Add(cacheTTL)",
                "line 41, added, \tdeadline := s.LastTurnEndedAt.Add(cacheTTL)",
                "lines left out",
                "line 92, removed, \t\tdelete(w.timers, id)",
                "line 95, \t}",
                "The deadline starts at the end of the last turn.",
                AccessibilityText.file(
                    path: "apps/runner/src/compact.ts", tag: "new", added: 2, removed: 0, locale: english),
                "line 1, added, const compactable = true;",
                "line 2, added, send(compactable);",
            ])
        #expect(
            inFrench.components(separatedBy: "\n") == [
                AccessibilityText.file(
                    path: "internal/executor/idle.go", tag: nil, added: 4, removed: 2, locale: french),
                "ligne 40, func (w *watcher) arm(s Session) {",
                "ligne 41, supprimée, \tdeadline := s.CreatedAt.Add(cacheTTL)",
                "ligne 41, ajoutée, \tdeadline := s.LastTurnEndedAt.Add(cacheTTL)",
                "lignes omises",
                "ligne 92, supprimée, \t\tdelete(w.timers, id)",
                "ligne 95, \t}",
                "The deadline starts at the end of the last turn.",
                AccessibilityText.file(
                    path: "apps/runner/src/compact.ts", tag: "nouveau", added: 2, removed: 0, locale: french),
                "ligne 1, ajoutée, const compactable = true;",
                "ligne 2, ajoutée, send(compactable);",
            ])
        let words = DiffCardContent.Status.allCases.map { $0.word(locale: french) }
        #expect(words == [nil, "nouveau", "supprimé", "renommé"])

        // The card reads it after its heading, which says the tag.
        let card = ConversationLayouts.card(
            header: CardHeader(
                symbol: .diff, title: "Review", tag: ConversationLayouts.diffTag(content, locale: english)),
            state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width, locale: english
        ) { ConversationLayouts.diffBody(content, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Review, 14 files") && card.spokenText.hasSuffix("\n" + inEnglish))
    }

    @Test func aPathOpensItsFileOnlyWhenItHasACommand() throws {
        var opening = content
        opening.excerpts[1].openCommand = "card/diff/open/1"

        let layout = ConversationLayouts.diffBody(opening, width: width, locale: english)

        #expect(layout.hits.count == 1, "the path of the first excerpt takes no click")
        let opener = try #require(layout.hits.first)
        let path = try text("apps/runner/src/compact.ts", in: layout)
        let new = try text("new", in: layout)
        let added = try text("+2", in: layout)
        #expect(opener.action == .command("card/diff/open/1"))
        #expect(opener.frame.minX < path.origin.x && opener.frame.maxX > new.origin.x + new.block.size.width)
        #expect(opener.frame.minY <= path.origin.y && opener.frame.maxY >= path.origin.y + path.block.size.height)
        #expect(opener.frame.maxX < added.origin.x, "the counts are not the path")
        #expect(opener.hoverFill == .fill, "it lights up under the pointer")
        #expect(opener.label == "Open apps/runner/src/compact.ts")
        let inFrench = ConversationLayouts.diffBody(opening, width: width, locale: french)
        #expect(inFrench.hits.first?.label == "Ouvrir apps/runner/src/compact.ts")
    }

    @Test func aLongExcerptFoldsUnderItsFirstLines() throws {
        let lines = (1...30).map { Line(kind: .addition, text: "line \($0)", newNumber: $0) }
        let long = DiffCardContent.Excerpt(
            path: "a.go", status: .added, added: 30, removed: 0, lines: lines, note: "The note.",
            foldCommand: "card/diff/fold/0")
        let folded = ConversationLayouts.diffBody(
            DiffCardContent(excerpts: [long], changedFiles: 1, added: 30, removed: 0), width: width, locale: english)
        var opened = long
        opened.showsAllLines = true
        let unfolded = ConversationLayouts.diffBody(
            DiffCardContent(excerpts: [opened], changedFiles: 1, added: 30, removed: 0), width: width, locale: english)
        var whole = long
        whole.foldCommand = nil
        let shownWhole = ConversationLayouts.diffBody(
            DiffCardContent(excerpts: [whole], changedFiles: 1, added: 30, removed: 0), width: width, locale: english)

        let visible = ConversationLayouts.visibleDiffLines
        #expect(fills(.additionBackground, in: folded).count == visible)
        #expect(fills(.additionBackground, in: unfolded).count == 30)
        #expect(fills(.additionBackground, in: shownWhole).count == 30, "no fold command, no fold")
        let fold = try #require(hit("card/diff/fold/0", in: folded))
        let well = try #require(fills(.fill, in: folded).first)
        let note = try text("The note.", in: folded)
        #expect(fold.label == "Show all 30 lines" && fold.isExpanded == false)
        #expect(fold.frame.minY >= well.maxY, "under the well")
        #expect(note.origin.y >= fold.frame.maxY, "the note under the fold")
        #expect(try #require(hit("card/diff/fold/0", in: unfolded)).isExpanded == true)
        #expect(hit("card/diff/fold/0", in: shownWhole) == nil)
        #expect(folded.spokenText.contains("line 20, added") && !folded.spokenText.contains("line 21, added"))
        #expect(unfolded.spokenText.contains("line 30, added"))
    }

    private func hit(_ command: String, in layout: RowLayout) -> RowHit? {
        layout.hits.first { $0.action == .command(command) }
    }
}
