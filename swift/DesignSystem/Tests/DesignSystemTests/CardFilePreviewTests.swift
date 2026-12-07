import AppKit
import CoreText
import Testing

@testable import DesignSystem

/// The body of the file preview card: the thumbnail of a PDF or a font, the click that opens it in
/// Quick Look, the tag and the button of its header, and what VoiceOver says of it.
@Suite struct CardFilePreviewTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    /// A US Letter page, standing and lying.
    private let letter = CGSize(width: 612, height: 792)
    private let landscape = CGSize(width: 792, height: 612)

    /// A PDF of pages of the given sizes, each filled with grey but a white margin.
    private func pdf(_ pages: [CGSize]) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pages.first ?? letter)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        for size in pages {
            var media = CGRect(origin: .zero, size: size)
            let info = [kCGPDFContextMediaBox: Data(bytes: &media, count: MemoryLayout<CGRect>.size) as CFData]
            context.beginPDFPage(info as CFDictionary)
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(media.insetBy(dx: 72, dy: 72))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// The bytes of Georgia, a font every Mac holds.
    private func georgia() throws -> Data {
        let font = CTFontCreateWithName("Georgia" as CFString, 0, nil)
        let url = try #require(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
        return try Data(contentsOf: url)
    }

    private func file(_ data: Data, _ kind: FilePreviewKind) throws -> FilePreviewCardContent.File {
        .ready(try #require(FilePreviewFile(data: data, kind: kind)))
    }

    /// An image a layout draws, where, and the radius of its corners.
    private struct Drawn {
        let image: RowImage
        let frame: CGRect
        let radius: CGFloat
    }

    private func images(_ layout: RowLayout) -> [Drawn] {
        layout.items.compactMap { item in
            if case .image(let image, let frame, let radius, _) = item {
                Drawn(image: image, frame: frame, radius: radius)
            } else {
                nil
            }
        }
    }

    private func body(_ content: FilePreviewCardContent, locale: Locale? = nil) -> RowLayout {
        ConversationLayouts.filePreviewBody(content, width: width, locale: locale ?? english)
    }

    @Test func aPDFShowsItsPageOnWhiteAsLargeAsTheBoxAllows() throws {
        let content = FilePreviewCardContent(
            kind: .pdf, path: "out/report.pdf", page: 2, file: try file(pdf([letter, landscape, letter]), .pdf))

        let layout = body(content)

        let drawn = try #require(images(layout).first)
        let box = ConversationLayouts.filePreviewHeight
        #expect(drawn.frame.origin == .zero, "under the title, on the left")
        #expect(drawn.frame.width == min(width, box * 2) || drawn.frame.height == box, "as large as the box allows")
        #expect(abs(drawn.frame.width / drawn.frame.height - landscape.width / landscape.height) < 0.01, "page 2")
        #expect(drawn.radius == Radius.tight)
        // The thumbnail is made at twice the largest box, its long edge.
        #expect(max(drawn.image.image.width, drawn.image.image.height) == ConversationLayouts.filePreviewPixels)
        // The margin of the page is white, its content grey.
        let pixels = try #require(Pixels(drawn.image.image))
        #expect(pixels.rgba(x: 2, y: 2) == [255, 255, 255, 255], "the paper")
        let middle = pixels.rgba(x: pixels.width / 2, y: pixels.height / 2)
        #expect(middle[0] < 200 && middle[0] == middle[2], "the grey of the page")
        // A click on the page opens Quick Look.
        let hit = try #require(layout.hits.first)
        #expect(hit.action == .command(ConversationLayouts.filePreviewQuickLookCommand))
        #expect(hit.frame == drawn.frame && hit.label == "Quick Look")
        // The path under it, grey and monospaced, cut at its head.
        let path = try #require(layout.texts.first)
        #expect(path.block.text.string == "out/report.pdf")
        #expect(path.origin.y > drawn.frame.maxY && path.origin.x == 0)
        #expect((path.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        let grey = path.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        #expect(layout.height == path.origin.y + path.block.size.height)
        #expect(layout.items.allSatisfy { $0.frame.maxX <= width }, "within its width")

        // A standing page takes the height of the box; without a path, nothing under it.
        let first = body(FilePreviewCardContent(kind: .pdf, file: try file(pdf([letter, landscape]), .pdf)))
        let page = try #require(images(first).first)
        #expect(page.frame.height == box && page.frame.width < box, "a page reads as a page")
        #expect(first.texts.isEmpty && first.height == page.frame.height)
    }

    @Test func aPDFTagsItsPagesAndShowsTheLastPastItsEnd() throws {
        let three = try file(pdf([letter, letter, letter]), .pdf)
        func tag(page: Int, _ file: FilePreviewCardContent.File = .loading, locale: Locale) -> String? {
            ConversationLayouts.filePreviewTag(
                FilePreviewCardContent(kind: .pdf, page: page, file: file), locale: locale)
        }

        #expect(tag(page: 1, three, locale: english) == "3 pages")
        #expect(tag(page: 2, three, locale: english) == "Page 2 of 3")
        #expect(tag(page: 9, three, locale: english) == "Page 3 of 3", "a page past the end shows the last")
        #expect(tag(page: 0, three, locale: english) == "3 pages", "no page shows the first")
        #expect(tag(page: 1, three, locale: french) == "3 pages")
        #expect(tag(page: 2, three, locale: french) == "Page 2 sur 3")
        #expect(tag(page: 1, try file(pdf([letter]), .pdf), locale: english) == nil, "nothing to say of one page")
        #expect(tag(page: 2, locale: english) == nil, "nothing before the file is read")
    }

    @Test func aFontShowsASentenceSetInIt() throws {
        let read = try #require(FilePreviewFile(data: try georgia(), kind: .font))
        let content = FilePreviewCardContent(kind: .font, path: "fonts/Georgia.ttf", file: .ready(read))

        let layout = body(content)

        #expect(read.fontName == "Georgia" && read.pageCount == 1)
        #expect(ConversationLayouts.filePreviewTag(content, locale: english) == "Georgia", "its name")
        let strings = layout.texts.map(\.block.text.string)
        #expect(
            strings == [
                "The quick brown fox jumps over the lazy dog", "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
                "abcdefghijklmnopqrstuvwxyz 0123456789", "fonts/Georgia.ttf",
            ])
        let fonts = layout.texts.prefix(3).map { $0.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }
        #expect(fonts.allSatisfy { $0?.familyName == "Georgia" }, "set in the font")
        #expect(fonts.first??.pointSize == NativeFont.style(.title).pointSize)
        #expect(fonts.last??.pointSize == NativeFont.style(.text).pointSize)
        let colors = layout.texts.prefix(3).map {
            $0.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        }
        let expected: [NativeColor] = [.textPrimary, .textSecondary, .textSecondary]
        #expect(colors == expected.map { Optional($0.nsColor) })
        #expect(layout.texts.prefix(3).allSatisfy { !$0.block.isSelectable }, "a sample, not text to copy")
        let hit = try #require(layout.hits.first)
        let path = try #require(layout.texts.last)
        #expect(hit.action == .command(ConversationLayouts.filePreviewQuickLookCommand))
        #expect(hit.frame.minY == 0 && hit.frame.maxY < path.origin.y, "the sample, not the path")
        #expect(images(layout).isEmpty)

        let translated = ConversationLayouts.filePreviewBody(content, width: width, locale: french)
        #expect(translated.texts.first?.block.text.string == "Portez ce vieux whisky au juge blond qui fume")
    }

    @Test func aFileNotReadKeepsItsRoomThenSaysItHasNoPreview() throws {
        let loading = body(FilePreviewCardContent(kind: .pdf, path: "out/report.pdf"))
        let fills = loading.items.filter { if case .fill = $0 { true } else { false } }
        #expect(fills.count == 1 && loading.hits.isEmpty, "a faint box, nothing to click")
        let box = ConversationLayouts.filePreviewHeight
        #expect(fills.first?.frame.size == CGSize(width: (box * 3 / 4).rounded(), height: box), "a standing page")
        let font = body(FilePreviewCardContent(kind: .font))
        #expect(font.items.first?.frame.size == CGSize(width: Size.messageImageWidth, height: Size.messageImageHeight))

        let missing = body(FilePreviewCardContent(kind: .font, file: .missing))
        #expect(missing.texts.map(\.block.text.string) == ["No preview"] && missing.hits.isEmpty)
        let translated = body(FilePreviewCardContent(kind: .font, file: .missing), locale: french)
        #expect(translated.texts.map(\.block.text.string) == ["Aucun aperçu"])

        for kind in FilePreviewKind.allCases {
            #expect(FilePreviewFile(data: Data("not a file".utf8), kind: kind) == nil, "\(kind)")
        }
        #expect(FilePreviewFile(data: try georgia(), kind: .pdf) == nil, "a font is no PDF")
        #expect(FilePreviewFile(data: pdf([letter]), kind: .font) == nil, "a PDF is no font")
        #expect(ConversationLayouts.filePreviewButtons(FilePreviewCardContent(kind: .pdf), locale: english).isEmpty)
    }

    @Test func theHeaderOffersQuickLookOnceTheFileIsRead() throws {
        let content = FilePreviewCardContent(kind: .pdf, file: try file(pdf([letter]), .pdf))

        let buttons = ConversationLayouts.filePreviewButtons(content, locale: english)
        let translated = ConversationLayouts.filePreviewButtons(content, locale: french)

        #expect(
            buttons == [
                CardHeaderButton(
                    symbol: .read, command: ConversationLayouts.filePreviewQuickLookCommand, label: "Quick Look")
            ])
        #expect(translated.map(\.label) == ["Coup d’œil"])
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .filePreview, title: "Report", trailing: buttons), state: .shown, isOpen: false,
            isSending: false, buttons: [], actions: [], width: 512, locale: english
        ) { ConversationLayouts.filePreviewBody(content, width: $0, locale: english) }
        let quickLook = card.hits.filter { $0.action == .command(ConversationLayouts.filePreviewQuickLookCommand) }
        #expect(quickLook.count == 2, "the eye of the header and the page")
    }

    @Test func voiceOverSaysWhatThePreviewShows() throws {
        let pages = try file(pdf([letter, letter, letter]), .pdf)
        // What VoiceOver says of each, in English then in French.
        let cases: [(FilePreviewCardContent, [String])] = [
            (
                FilePreviewCardContent(kind: .pdf, path: "out/report.pdf", page: 2, file: pages),
                ["Preview of page 2 of 3, out/report.pdf", "Aperçu de la page 2 sur 3, out/report.pdf"]
            ),
            (
                FilePreviewCardContent(kind: .pdf, file: try file(pdf([letter]), .pdf)),
                ["Preview of the page", "Aperçu de la page"]
            ),
            (
                FilePreviewCardContent(kind: .font, file: try file(try georgia(), .font)),
                ["Sample of the font Georgia", "Échantillon de la police Georgia"]
            ),
            (FilePreviewCardContent(kind: .pdf), ["Loading the preview", "Chargement de l’aperçu"]),
            (FilePreviewCardContent(kind: .pdf, file: .missing), ["No preview", "Aucun aperçu"]),
        ]

        for (content, spoken) in cases {
            #expect([body(content).spokenText, body(content, locale: french).spokenText] == spoken)
        }
        // The card reads it after its heading and its tag.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .filePreview, title: "Report", tag: "3 pages"), state: .shown, isOpen: false,
            isSending: false, buttons: [], actions: [], width: 512, locale: english
        ) { ConversationLayouts.filePreviewBody(cases[0].0, width: $0, locale: english) }
        #expect(card.spokenText == "Report, 3 pages\nPreview of page 2 of 3, out/report.pdf")
    }

    @Test func aFileIsReadOnceByItsKey() throws {
        let data = pdf([letter, letter])
        let key = "card-asset/m/ses_1/ast_\(UUID().uuidString)"

        let first = try #require(FilePreviewFile.cached(key: key, data: data, kind: .pdf))
        let again = FilePreviewFile.cached(key: key, data: Data(), kind: .pdf)

        #expect(again === first, "the bytes of a key never change")
        #expect(first.thumbnail(page: 1, maxPixelSize: 100) === first.thumbnail(page: 1, maxPixelSize: 100))
        #expect(first.thumbnail(page: 1, maxPixelSize: 100) !== first.thumbnail(page: 2, maxPixelSize: 100))
        let broken = "card-asset/m/ses_1/ast_\(UUID().uuidString)"
        #expect(FilePreviewFile.cached(key: broken, data: Data("x".utf8), kind: .pdf) == nil)
        #expect(FilePreviewFile.cached(key: broken, data: data, kind: .pdf) == nil, "read once, even when broken")
    }
}
