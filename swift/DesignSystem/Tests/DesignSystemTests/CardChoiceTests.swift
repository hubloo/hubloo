import AppKit
import Testing

@testable import DesignSystem

/// The choice card: its options and how a click picks them, its footer, its previews, the answer in
/// the words of the user, what VoiceOver says of it and the line it folds into once answered.
@Suite struct CardChoiceTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let header = CardHeader(symbol: .choice, title: "Where should the views live?")
    private let options: [ChoiceCardContent.Option] = [
        .init(label: "In the events", detail: "They replay with the thread.", recommended: true),
        .init(label: "In a table"),
        .init(label: "Nowhere", detail: "  "),
    ]

    private func card(_ content: ChoiceCardContent, state: CardDisplayState? = nil, open: Bool = false)
        -> RowLayout
    {
        let state = state ?? .waiting(decline: .dismiss(locale: english))
        let buttons =
            if case .waiting = state {
                ConversationLayouts.choiceButtons(content, canSend: !content.picked.isEmpty, locale: english)
            } else {
                [CardFooterButton]()
            }
        return ConversationLayouts.card(
            header: header, state: state, isOpen: open, isSending: false, buttons: buttons, actions: [],
            width: width, locale: english
        ) { ConversationLayouts.choiceBody(content, width: $0, locale: english) }
    }

    private func body(_ content: ChoiceCardContent, locale: Locale? = nil) -> RowLayout {
        ConversationLayouts.choiceBody(content, width: 466, locale: locale ?? english)
    }

    private func symbols(_ layout: RowLayout) -> [Symbol] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, _, _, _, _) = item { symbol } else { nil }
        }
    }

    private func color(of text: String, in layout: RowLayout) -> NSColor? {
        let block = layout.texts.first { $0.block.text.string == text }?.block
        return block?.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    @Test func aClickOnAnOptionOfACardOfOnePicksIt() throws {
        let content = ChoiceCardContent(options: options)
        let laid = body(content)

        // Each option its number in the column of the icons, its label, "Recommended" in grey after
        // the one the agent recommends, its detail in grey; a detail of blanks shows nothing.
        let strings = laid.texts.map(\.block.text.string)
        #expect(
            strings == [
                "1", "In the events · Recommended", "They replay with the thread.", "2", "In a table", "3", "Nowhere",
            ])
        let isNumber = { (text: (block: TextBlock, origin: CGPoint)) in
            ["1", "2", "3"].contains(text.block.text.string)
        }
        #expect(laid.texts.filter(isNumber).allSatisfy { $0.origin.x < 0 }, "the numbers hang in the column of icons")
        #expect(laid.texts.filter { !isNumber($0) }.allSatisfy { $0.origin.x == 0 }, "the labels under the title")
        #expect(color(of: "They replay with the thread.", in: laid) == NativeColor.textSecondary.nsColor)
        #expect(laid.texts.allSatisfy { !$0.block.isSelectable }, "the texts of buttons, which a click presses")
        #expect(symbols(laid).isEmpty, "no box on a card of one option")

        // One place a click picks each option, in their order, lit under the pointer.
        #expect(laid.hits.map(\.action) == (0..<3).map { .command(ChoiceCardContent.pickCommand($0)) })
        #expect(laid.hits.allSatisfy { $0.hoverFill == .fill })
        #expect(laid.hits.map(\.label) == ["In the events", "In a table", "Nowhere"])
        let frames = laid.hits.map(\.frame)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxY <= $1.minY }, "one under the other")
        #expect(frames.last?.maxY == laid.height)

        // The footer has no button to send: a click on an option answers. The chrome's "Dismiss"
        // declines at once.
        #expect(ConversationLayouts.choiceButtons(content, canSend: true, locale: english).isEmpty)
        let whole = card(content)
        let dismiss = try #require(whole.hits.first { $0.action == .command(CardCommand.decline) })
        #expect(dismiss.label == "Dismiss")
        #expect(!whole.hits.contains { $0.action == .command(CardCommand.declineWithReason) }, "it never asks why")
    }

    @Test func aCardOfSeveralChecksItsOptionsThenSends() throws {
        let content = ChoiceCardContent(options: options, multiple: true, picked: [2])
        let laid = body(content)

        #expect(symbols(laid) == [.taskPending, .taskPending, .taskDone], "a box per option, the third checked")
        #expect(!laid.texts.contains { $0.block.text.string == "1" }, "its boxes stand for the numbers")
        #expect(laid.hits.map(\.label) == ["In the events, unchecked", "In a table, unchecked", "Nowhere, checked"])

        let buttons = ConversationLayouts.choiceButtons(content, canSend: true, locale: english)
        #expect(buttons == [CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary)])
        #expect(ConversationLayouts.choiceButtons(content, canSend: true, locale: french).map(\.title) == ["Envoyer"])
        let idle = ConversationLayouts.choiceButtons(content, canSend: false, locale: english)
        #expect(idle.map(\.isEnabled) == [false], "grey until something is checked")
        let whole = card(content)
        let dismiss = try #require(whole.hits.first { $0.action == .command(CardCommand.decline) })
        let send = try #require(whole.hits.first { $0.action == .command(CardCommand.answer) })
        #expect(dismiss.frame.maxX < send.frame.minX, "the decline on the left")
    }

    @Test func anAnswerInTheWordsOfTheUserOpensItsFieldInTheSlot() throws {
        let offered = ChoiceCardContent(options: options, other: .field(entryID: "itm_7", isActive: false))
        let line = body(offered)

        #expect(line.texts.last?.block.text.string == "Other answer…")
        #expect(color(of: "Other answer…", in: line) == NativeColor.textSecondary.nsColor)
        #expect(symbols(line) == [.edit])
        let opens = line.hits.filter { $0.action == .command(CardCommand.activate) }
        #expect(opens.count == 1, "one element for VoiceOver, not the line and the slot")
        let open = try #require(opens.first)
        #expect(open.hoverFill == .fill && open.label == "Other answer…")
        #expect(line.slots.isEmpty, "no field until the line is clicked")
        #expect(ConversationLayouts.choiceButtons(offered, canSend: false, locale: english).isEmpty)

        let writing = ChoiceCardContent(options: options, other: .field(entryID: "itm_7", isActive: true))
        let field = body(writing)

        let slot = try #require(field.slots.first)
        #expect(slot.key == CardCommand.slot("itm_7"))
        #expect(slot.frame.minX == 0 && slot.frame.maxX == 466 && slot.frame.maxY == field.height)
        #expect(field.height == line.height, "the field takes the height of its line")
        #expect(!field.texts.contains { $0.block.text.string == "Other answer…" }, "the field says it itself")
        #expect(!field.hits.contains { $0.action == .command(CardCommand.activate) })
        let send = ConversationLayouts.choiceButtons(writing, canSend: false, locale: english)
        #expect(send.map(\.command) == [CardCommand.answer], "once the field is open, Send sends it")
        #expect(send.map(\.isEnabled) == [false], "grey until something is written")
    }

    @Test func optionsWithPreviewsStandSideBySideUnderTheirImages() throws {
        let image = try #require(Self.image())
        let content = ChoiceCardContent(options: [
            .init(label: "A sidebar", recommended: true, preview: .image(image)),
            .init(label: "One column", preview: .loading),
            .init(label: "Tabs", preview: .missing),
        ])
        let laid = body(content)

        let drawn: [(frame: CGRect, fit: ImageFit)] = laid.items.compactMap { item in
            if case .image(_, let frame, _, let fit) = item { (frame, fit) } else { nil }
        }
        #expect(drawn.count == 1 && drawn.first?.fit == .fit, "the image fitted whole")
        let boxes: [CGRect] = laid.items.compactMap { item in
            if case .fill(let frame, _, .fill) = item { frame } else { nil }
        }
        #expect(boxes.count == 2, "a faint box for the image on its way and the one missing")
        #expect(symbols(laid) == [.photo], "the missing image says so")
        let columns = laid.hits.map(\.frame)
        #expect(columns.count == 3)
        #expect(Set(columns.map(\.minY)).count == 1, "side by side, on one line")
        #expect(zip(columns, columns.dropFirst()).allSatisfy { $0.maxX <= $1.minX })
        let label = try #require(laid.texts.first { $0.block.text.string == "A sidebar · Recommended" })
        #expect(label.origin.y > (drawn.first?.frame.maxY ?? .infinity), "each option under its image")

        // A narrow card puts two options on a line, then the others under them.
        let narrow = ConversationLayouts.choiceBody(
            ChoiceCardContent(options: Array(repeating: .init(label: "x", preview: .loading), count: 4)), width: 320,
            locale: english)
        #expect(Set(narrow.hits.map(\.frame.minY)).count == 2)
        // The images decode at twice the box they are drawn in.
        let pixels = ConversationLayouts.choicePreviewPixels(options: 3, cardWidth: width)
        let box = try #require(drawn.first?.frame)
        #expect(CGFloat(pixels) >= box.width * 2 && CGFloat(pixels) <= box.width * 2 + 1)
    }

    @Test func anAnsweredCardFoldsIntoTheLabelsPicked() throws {
        let content = ChoiceCardContent(
            options: options, multiple: true, other: .written("Screenshots too"), picked: [0, 1], isWaiting: false)

        #expect(
            ConversationLayouts.choiceSummary(content, locale: english)
                == "In the events, In a table, and Screenshots too")
        let one = ChoiceCardContent(options: options, picked: [1], isWaiting: false)
        #expect(ConversationLayouts.choiceSummary(one, locale: english) == "In a table")
        let two = ChoiceCardContent(options: options, multiple: true, picked: [2, 0], isWaiting: false)
        #expect(ConversationLayouts.choiceSummary(two, locale: english) == "In the events and Nowhere")
        #expect(ConversationLayouts.choiceSummary(two, locale: french) == "In the events et Nowhere")

        let summary = ConversationLayouts.choiceSummary(one, locale: english)
        let folded = card(one, state: .answered(summary: summary, time: "14:12"))
        #expect(folded.height == ConversationLayouts.cardHeaderHeight, "folded into one line")
        #expect(folded.texts.map(\.block.text.string) == ["Where should the views live?", "· In a table", "14:12"])
        #expect(folded.hits.map(\.action) == [.command(CardCommand.open)], "no option left to pick")

        // Opened, it marks what was picked, the options left out grey, and what was written.
        let opened = body(content)
        #expect(opened.hits.isEmpty)
        #expect(symbols(opened) == [.checkmark, .checkmark, .edit])
        #expect(color(of: "In a table", in: opened) == NativeColor.textPrimary.nsColor)
        #expect(color(of: "Nowhere", in: opened) == NativeColor.textSecondary.nsColor)
        #expect(opened.texts.last?.block.text.string == "Screenshots too")
        #expect(opened.texts.filter { $0.block.text.string.count > 1 }.allSatisfy { $0.block.isSelectable })
        // Cancelled, nothing was picked: the options keep their numbers and their color.
        let cancelled = body(ChoiceCardContent(options: options, isWaiting: false))
        #expect(cancelled.hits.isEmpty && symbols(cancelled).isEmpty)
        #expect(color(of: "In a table", in: cancelled) == NativeColor.textPrimary.nsColor)
    }

    @Test func voiceOverReadsEachOptionASentenceInTheLanguageOfTheReader() {
        let content = ChoiceCardContent(
            options: options, multiple: true, other: .field(entryID: "itm_7", isActive: false), picked: [1])

        #expect(
            body(content).spokenText
                == """
                1, In the events, Recommended, unchecked, They replay with the thread.
                2, In a table, checked
                3, Nowhere, unchecked
                Other answer…
                """)
        #expect(
            body(content, locale: french).spokenText
                == """
                1, In the events, Recommandée, non cochée, They replay with the thread.
                2, In a table, cochée
                3, Nowhere, non cochée
                Autre réponse…
                """)
        let answered = ChoiceCardContent(options: options, other: .written("Later"), picked: [0], isWaiting: false)
        #expect(
            body(answered).spokenText
                == "1, In the events, Recommended, chosen, They replay with the thread.\n2, In a table\n3, Nowhere\n"
                + "Other answer, Later")
        #expect(body(answered, locale: french).spokenText.contains("choisie"))
        // The card reads its title and that it waits, then its body.
        let whole = card(content)
        #expect(whole.spokenText.hasPrefix("Where should the views live?, waiting for your answer\n1, In the events"))
    }

    @Test func aCommandNamesTheOptionItPicks() {
        #expect(ChoiceCardContent.pickCommand(2) == "card/choice/pick/2")
        #expect(ChoiceCardContent.option(of: ChoiceCardContent.pickCommand(3)) == 3)
        #expect(ChoiceCardContent.option(of: "card/choice/pick/-1") == nil)
        #expect(ChoiceCardContent.option(of: "card/choice/pick/x") == nil)
        #expect(ChoiceCardContent.option(of: CardCommand.answer) == nil)
        // Two cards that say the same are the same, as the conversation compares them.
        #expect(ChoiceCardContent(options: options) == ChoiceCardContent(options: options, picked: []))
        #expect(ChoicePreview.loading != ChoicePreview.missing)
    }

    /// A small image to preview, red.
    private static func image() -> RowImage? {
        let context = CGContext(
            data: nil, width: 16, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 16, height: 10))
        return context?.makeImage().map(RowImage.init)
    }
}
