import AppKit
import Testing

@testable import DesignSystem

/// The body of the compare card: its caption, its two images side by side in one box, the name of
/// each above it, what it draws while an image comes or could not, and what VoiceOver says of it.
@Suite struct CardCompareTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let caption = "The button now lines up with the fields."

    private func image(_ width: Int, _ height: Int) throws -> RowImage {
        try MessageImageLayoutTests.image(width: width, height: height)
    }

    /// The frames of the images a layout draws, from the left.
    private func images(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .image(_, let frame, _, let fit) = item, fit == .fit { frame } else { nil }
        }.sorted { $0.minX < $1.minX }
    }

    /// The frames of the boxes a layout fills, from the left.
    private func boxes(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item, color == .fill { frame } else { nil }
        }.sorted { $0.minX < $1.minX }
    }

    private func symbols(_ layout: RowLayout) -> [(Symbol, CGRect)] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, let frame, _, let color, _) = item, color == .textSecondary {
                (symbol, frame)
            } else {
                nil
            }
        }
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    @Test func theTwoImagesStandSideBySideInOneBoxNamedAboveThem() throws {
        let content = CompareCardContent(
            before: .init(label: "main", image: try image(760, 560)),
            after: .init(label: "fix/login-button", image: try image(760, 560)), caption: caption,
            aspect: 760.0 / 560.0)

        let layout = ConversationLayouts.compareBody(content, width: width, locale: english)

        let frames = images(layout)
        try #require(frames.count == 2)
        #expect(frames[0].size == frames[1].size, "one box for both")
        #expect(frames[0].minY == frames[1].minY)
        #expect(frames[0].minX == 0 && frames[1].minX == frames[0].maxX + Spacing.s)
        #expect(frames[1].maxX <= width, "within its width")
        #expect(abs(frames[0].width / frames[0].height - 760.0 / 560.0) < 0.01, "in the shape of the images")
        #expect(frames[0].width == ((width - Spacing.s) / 2).rounded(.down), "half the body each")
        // The caption first, under the title, then the names, grey, each above its image.
        let said = try text(caption, in: layout)
        #expect(said.origin == .zero)
        for (name, frame) in zip(["main", "fix/login-button"], frames) {
            let label = try text(name, in: layout)
            #expect(label.origin.x == frame.minX)
            #expect(label.origin.y >= said.origin.y + said.block.size.height)
            #expect(label.origin.y + label.block.size.height < frame.minY)
            let grey = label.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            #expect(grey == NativeColor.textSecondary.nsColor)
        }
        #expect(layout.height == frames[0].maxY)
        // A click on an image shows it in Quick Look, named by what is written above it.
        #expect(layout.hits.map(\.frame) == frames)
        #expect(
            layout.hits.map(\.action) == [
                .command(ConversationLayouts.compareLookCommand(0)), .command("card/compare/look/1"),
            ])
        #expect(layout.hits.map(\.label) == ["Show main in Quick Look", "Show fix/login-button in Quick Look"])
        let inFrench = ConversationLayouts.compareBody(content, width: width, locale: french)
        #expect(inFrench.hits.first?.label == "Afficher main dans Coup d’œil")
    }

    @Test func onlyAnImageThatIsThereOpensInQuickLook() throws {
        let content = CompareCardContent(
            before: .init(), after: .init(image: try image(8, 8)), aspect: 1)

        let layout = ConversationLayouts.compareBody(content, width: width, locale: english)

        #expect(layout.hits.map(\.action) == [.command("card/compare/look/1")])
        #expect(layout.hits.first?.label == "Show After in Quick Look")
    }

    @Test func aTallImageIsHeldToThreeQuartersOfTheWidth() throws {
        let phone = 390.0 / 844.0
        let content = CompareCardContent(
            before: .init(image: try image(390, 844)), after: .init(image: try image(390, 844)), aspect: phone)

        let layout = ConversationLayouts.compareBody(content, width: width, locale: english)

        let frames = images(layout)
        try #require(frames.count == 2)
        #expect(frames[0].height == (width * 0.75).rounded(.down))
        #expect(abs(frames[0].width / frames[0].height - phone) < 0.01)
        #expect(frames[1].minX == frames[0].maxX + Spacing.s, "side by side from the left")
    }

    @Test func withoutTheSizeTheImagesTakeTheShapeOfTheFirstDecoded() throws {
        let content = CompareCardContent(before: .init(), after: .init(image: try image(400, 200)))

        let layout = ConversationLayouts.compareBody(content, width: width, locale: english)

        let after = try #require(images(layout).first)
        #expect(abs(after.width / after.height - 2) < 0.01)
        let before = try #require(boxes(layout).first)
        #expect(before.size == after.size, "the box of the image to come is the same")
    }

    @Test func anImageToComeLeavesItsBoxAndOneThatCouldNotSaysSo() {
        let content = CompareCardContent(
            before: .init(), after: .init(isMissing: true), caption: caption, aspect: 16.0 / 10.0)

        let layout = ConversationLayouts.compareBody(content, width: width, locale: english)

        #expect(images(layout).isEmpty)
        let filled = boxes(layout)
        #expect(filled.count == 2 && filled[0].size == filled[1].size)
        let marks = symbols(layout)
        #expect(marks.count == 1, "nothing in the box of the image to come")
        #expect(marks.first?.0 == .alert && marks.first?.1 == filled[1], "the alert in the box that could not come")
        #expect(layout.imageCount == 0)
    }

    @Test func anImageWithoutALabelIsNamedByItsPlace() {
        let content = CompareCardContent(before: .init(label: "  "), after: .init(), aspect: 1)

        let inEnglish = ConversationLayouts.compareBody(content, width: width, locale: english)
        let inFrench = ConversationLayouts.compareBody(content, width: width, locale: french)

        #expect(inEnglish.texts.map(\.block.text.string) == ["Before", "After"], "no caption, nothing above")
        #expect(inFrench.texts.map(\.block.text.string) == ["Avant", "Après"])
        #expect(inEnglish.texts.first?.origin.y == 0)
    }

    @Test func aComparisonSaysItsCaptionAndBothImages() throws {
        let content = CompareCardContent(
            before: .init(label: "main", image: try image(8, 8)), after: .init(isMissing: true),
            caption: "  \(caption)  ", aspect: 1)

        let inEnglish = ConversationLayouts.compareBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.compareBody(content, width: width, locale: french).spokenText

        #expect(inEnglish == "\(caption)\nBefore, main\nAfter, image not available")
        #expect(inFrench == "\(caption)\nAvant, main\nAprès, image indisponible")
        // The card reads it after its heading.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .compare, title: "Sign-in"), state: .shown, isOpen: false, isSending: false,
            buttons: [], actions: [], width: 512, locale: english
        ) { ConversationLayouts.compareBody(content, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Sign-in") && card.spokenText.hasSuffix("\n" + inEnglish))
    }

    @Test func theImagesAreAskedAtTwiceTheirBox() {
        let cardWidth: CGFloat = 512
        let body = ConversationLayouts.cardBodyWidth(cardWidth)
        for aspect in [16.0 / 10.0, 1, 390.0 / 844.0] as [CGFloat] {
            let pixels = ConversationLayouts.compareImagePixels(aspect: aspect, cardWidth: cardWidth)
            let box = CompareCardContent(before: .init(), after: .init(), aspect: aspect)
            let frame = boxes(ConversationLayouts.compareBody(box, width: body, locale: english))[0]
            #expect(CGFloat(pixels) == (max(frame.width, frame.height) * 2).rounded(.up), "\(aspect)")
        }
        let unknown = ConversationLayouts.compareImagePixels(aspect: nil, cardWidth: cardWidth)
        #expect(CGFloat(unknown) == (body * 0.75).rounded(.down) * 2, "the tallest box any image may get")
    }

    @Test func twoComparisonsAreTheSameWhenTheyShowTheSameImages() throws {
        let shown = try image(8, 8)
        let one = CompareCardContent(before: .init(label: "main", image: shown), after: .init(), aspect: 1)
        var other = one

        #expect(one == other && one.hashValue == other.hashValue)
        other.after.isMissing = true
        #expect(one != other)
        other = one
        other.before.image = try image(8, 8)
        #expect(one != other, "another image, decoded apart")
    }
}
