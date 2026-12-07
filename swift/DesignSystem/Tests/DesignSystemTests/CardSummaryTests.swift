import AppKit
import Testing

@testable import DesignSystem

/// The card of a completed session: its summary, its facts, its images and what is left to do, in
/// both languages, and what VoiceOver says of it.
@Suite struct CardSummaryTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private func link(_ address: String) throws -> SummaryCardContent.Link {
        SummaryCardContent.Link(label: "#431", url: try #require(URL(string: address)))
    }

    private func full() throws -> SummaryCardContent {
        SummaryCardContent(
            summary: "Idle sessions are compacted before the cache expires.",
            changes: .init(files: 14, added: 186, removed: 41), tests: .init(passed: 1284, failed: 2),
            pullRequest: try link("https://github.com/acme/app/pull/431"),
            images: [.init(aspect: 1.6, caption: "The mark of a compaction")],
            followUps: ["Measure the savings in production"])
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func color(of substring: String, in text: NSAttributedString) -> NSColor? {
        let range = (text.string as NSString).range(of: substring)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func fills(_ layout: RowLayout) -> [(frame: CGRect, color: NativeColor)] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item { (frame, color) } else { nil }
        }
    }

    private func symbols(_ layout: RowLayout) -> [Symbol] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, _, _, let color, _) = item, color == .textSecondary { symbol } else { nil }
        }
    }

    @Test func aSummaryDrawsItsTextThenItsFactsThenItsImagesThenWhatIsLeft() throws {
        let layout = ConversationLayouts.summaryBody(try full(), width: width, locale: english)

        let summary = try text("Idle sessions are compacted before the cache expires.", in: layout)
        #expect(summary.origin == .zero, "the summary starts the body")
        // The facts: grey labels in a column, their values after it on their baseline.
        let labels = try ["Changes", "Tests", "Pull request"].map { try text($0, in: layout) }
        let values = try ["14 files  +186  \(Format.minus)41", "1,284 passed and 2 failed", "#431"].map {
            try text($0, in: layout)
        }
        #expect(Set(labels.map(\.origin.x)) == [0])
        let column = labels.map(\.block.usedWidth).max() ?? 0
        #expect(Set(values.map(\.origin.x)).count == 1 && values[0].origin.x > column)
        for (label, value) in zip(labels, values) {
            #expect(label.origin.y > summary.origin.y + summary.block.size.height - 0.5)
            #expect(abs(label.origin.y + label.block.firstBaseline - value.origin.y - value.block.firstBaseline) < 0.5)
            let grey = label.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            #expect(grey == NativeColor.textSecondary.nsColor)
        }
        // The lines in the colors of a diff, signed; a failure in red, named.
        #expect(color(of: "+186", in: values[0].block.text) == NativeColor.addition.nsColor)
        #expect(color(of: "\(Format.minus)41", in: values[0].block.text) == NativeColor.removal.nsColor)
        #expect(color(of: "14 files", in: values[0].block.text) == NativeColor.textPrimary.nsColor)
        #expect(color(of: "2 failed", in: values[1].block.text) == NativeColor.danger.nsColor)
        #expect(color(of: "1,284 passed", in: values[1].block.text) == NativeColor.textPrimary.nsColor)
        // The pull request is written as a link of a message.
        let pull = values[2].block.text
        let opened = pull.attribute(.link, at: 0, effectiveRange: nil) as? URL
        #expect(opened == URL(string: "https://github.com/acme/app/pull/431"))
        #expect(color(of: "#431", in: pull) == NativeColor.accentText.nsColor)
        // The image, a faint box of its shape until it comes, over its caption.
        let box = try #require(fills(layout).first)
        #expect(box.color == .fill)
        #expect(box.frame.minY > values[2].origin.y + values[2].block.size.height)
        #expect(abs(box.frame.width / box.frame.height - 1.6) < 0.05)
        let caption = try text("The mark of a compaction", in: layout)
        #expect(caption.origin.y > box.frame.maxY && caption.origin.x == box.frame.minX)
        // What is left, under a grey heading, each after the box of a task.
        let heading = try text("Left to do", in: layout)
        let item = try text("Measure the savings in production", in: layout)
        #expect(heading.origin.y > caption.origin.y && item.origin.y > heading.origin.y)
        #expect(symbols(layout) == [.taskPending])
        #expect(layout.height >= item.origin.y + item.block.size.height)
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width + 0.5 }, "within its width")
        // A click on the image opens it; nothing else of the body takes one.
        let hit = try #require(layout.hits.first)
        #expect(layout.hits.count == 1 && hit.frame == box.frame)
        #expect(hit.action == .command(SummaryCardContent.imageCommand(0)) && hit.label == "Open image 1")
        #expect(SummaryCardContent.imageIndex(of: SummaryCardContent.imageCommand(3)) == 3)
        #expect(SummaryCardContent.imageIndex(of: SummaryCardContent.foldCommand) == nil)
    }

    @Test func aLongSummaryFoldsUnderItsFirstLines() throws {
        let long = (1...40).map { "Step \($0) of the work is done and checked." }.joined(separator: " ")
        let content = SummaryCardContent(summary: long, followUps: ["Ship it"])

        let folded = ConversationLayouts.summaryBody(content, width: width, locale: english)
        let whole = ConversationLayouts.summaryBody(content, showsAll: true, width: width, locale: english)

        let cut = try text(long, in: folded)
        let all = try text(long, in: whole)
        let line = TextBlock(NativeText.label("X", style: .text), width: width).size.height
        #expect(abs(cut.block.size.height - line * CGFloat(SummaryLayout.summaryLines)) < line / 2)
        #expect(all.block.size.height > cut.block.size.height * 2)
        let total = Int((all.block.size.height / line).rounded())
        let fold = try #require(folded.hits.first)
        #expect(fold.action == .command(SummaryCardContent.foldCommand) && fold.label == "Show all \(total) lines")
        #expect(fold.frame.minY >= cut.block.size.height && fold.isExpanded == false)
        #expect(whole.hits.first?.label == "Show less" && whole.hits.first?.isExpanded == true)
        // What follows starts under the fold, and VoiceOver reads the summary whole either way.
        #expect(try text("Left to do", in: folded).origin.y > fold.frame.maxY)
        #expect(folded.spokenText.hasPrefix(long) && whole.spokenText.hasPrefix(long))
        // A short summary has no fold.
        let short = ConversationLayouts.summaryBody(SummaryCardContent(summary: "Done."), width: width, locale: english)
        #expect(short.hits.isEmpty)
    }

    @Test func aSummaryAloneDrawsItsTextAlone() {
        let content = SummaryCardContent(
            summary: "Renamed the settings keys.", changes: .init(files: 0, added: 0, removed: 0),
            tests: .init(passed: 0), followUps: ["  ", ""])

        let layout = ConversationLayouts.summaryBody(content, width: width, locale: english)

        #expect(layout.texts.map(\.block.text.string) == ["Renamed the settings keys."], "no count of nothing")
        #expect(fills(layout).isEmpty && symbols(layout).isEmpty)
        #expect(layout.spokenText == "Renamed the settings keys.")
    }

    @Test func aCountOfZeroIsLeftOut() throws {
        let content = SummaryCardContent(
            summary: "Done.", changes: .init(files: 3, added: 12, removed: 0),
            tests: .init(passed: 0, failed: 0, skipped: 4))

        let layout = ConversationLayouts.summaryBody(content, width: width, locale: english)

        _ = try text("3 files  +12", in: layout)
        _ = try text("4 skipped", in: layout)
    }

    @Test func manyChangedFilesAreTheLeastTheyAre() throws {
        let content = SummaryCardContent(
            summary: "Done.", changes: .init(files: 500, added: 9000, removed: 20, isTruncated: true))

        let inEnglish = ConversationLayouts.summaryBody(content, width: width, locale: english)
        let inFrench = ConversationLayouts.summaryBody(content, width: width, locale: french)

        #expect(inEnglish.texts.contains { $0.block.text.string.hasPrefix("At least 500 files") })
        #expect(inFrench.texts.contains { $0.block.text.string.hasPrefix("Au moins 500 fichiers") })
    }

    @Test func theImagesKeepTheirShapeAndSayWhetherTheyCome() throws {
        let image = try #require(Self.image(width: 400, height: 200))
        let content = SummaryCardContent(
            summary: "Done.",
            images: [
                .init(image: image), .init(aspect: 1), .init(aspect: 0.5, isMissing: true),
                .init(aspect: 2), .init(aspect: 2),
            ])

        let layout = ConversationLayouts.summaryBody(content, width: width, locale: english)

        #expect(layout.imageCount == 1)
        let drawn: [CGRect] = layout.items.compactMap { item in
            if case .image(_, let frame, _, let fit) = item, fit == .fill { frame } else { nil }
        }
        #expect(drawn.map { $0.width / $0.height } == [2])
        let boxes = fills(layout).map(\.frame)
        #expect(boxes.count == 4, "a box for each image still to come or missing")
        #expect(symbols(layout) == [.photo], "a missing image says so")
        // They wrap within the width of the body, the thumbnails of a line on one bottom.
        let rows = Set((drawn + boxes).map(\.maxY))
        #expect(rows.count == 2)
        #expect((drawn + boxes).allSatisfy { $0.maxX <= width })
        // Each opens on a click, but the one that will not come.
        let opened = layout.hits.map(\.action)
        #expect(opened == [0, 1, 3, 4].map { .command(SummaryCardContent.imageCommand($0)) })
    }

    @Test func aSummarySpeaksItsFactsInEnglishAndFrench() throws {
        let content = try full()

        let inEnglish = ConversationLayouts.summaryBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.summaryBody(content, width: width, locale: french).spokenText

        let diffEnglish = try #require(AccessibilityText.diff(added: 186, removed: 41, locale: english))
        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "Idle sessions are compacted before the cache expires.",
                "Changes, 14 files, \(diffEnglish)",
                "Tests, 1,284 passed and 2 failed",
                "Pull request, #431",
                AccessibilityText.images(1, locale: english),
                "The mark of a compaction",
                "Left to do",
                "Measure the savings in production",
            ])
        let diffFrench = try #require(AccessibilityText.diff(added: 186, removed: 41, locale: french))
        let passed = Format.count(1284, locale: french)
        #expect(
            inFrench.components(separatedBy: "\n") == [
                "Idle sessions are compacted before the cache expires.",
                "Modifications, 14 fichiers, \(diffFrench)",
                "Tests, \(passed) réussis et 2 en échec",
                "Pull request, #431",
                AccessibilityText.images(1, locale: french),
                "The mark of a compaction",
                "Reste à faire",
                "Measure the savings in production",
            ])
        // The card reads it after its heading, its title in the language of the reader.
        #expect(ConversationLayouts.summaryTitle(locale: french) == "Session terminée")
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .summary, title: ConversationLayouts.summaryTitle(locale: english)),
            state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: 512, locale: english
        ) { ConversationLayouts.summaryBody(content, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Session complete") && card.spokenText.hasSuffix("\n" + inEnglish))
    }

    @Test func theTestsAreWordedInTheLanguageOfTheReader() {
        let words = SummaryWords(locale: french)

        let one = words.tests(.init(passed: 1, failed: 1, skipped: 1)).map(\.text)
        #expect(one == ["1 réussi", "1 en échec", "1 ignoré"])
        #expect(words.tests(.init(passed: 2, skipped: 3)).map(\.text) == ["2 réussis", "3 ignorés"])
        #expect(words.files(.init(files: 1, added: 0, removed: 0)) == "1 fichier")
        #expect(SummaryWords(locale: english).files(.init(files: 1, added: 0, removed: 0)) == "1 file")
        #expect(words.openImage(2) == "Ouvrir l’image 2")
    }

    @Test func aPullRequestTheAgentCannotOpenIsPlainText() throws {
        var content = try full()
        content.pullRequest = try link("javascript:alert(1)")

        let layout = ConversationLayouts.summaryBody(content, width: width, locale: english)

        let pull = try text("#431", in: layout)
        #expect(pull.block.text.attribute(.link, at: 0, effectiveRange: nil) == nil)
        #expect(color(of: "#431", in: pull.block.text) == NativeColor.textPrimary.nsColor)
    }

    /// A plain image of width by height pixels.
    private static func image(width: Int, height: Int) -> RowImage? {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return context?.makeImage().map(RowImage.init)
    }
}
