import AppKit
import ImageIO
import Testing

@testable import DesignSystem

/// The annotation card: its image as it shows and the marks drawn on it, the notes under it, the
/// height of its editor, its buttons, the line it folds into once answered, and what VoiceOver says
/// of it.
@Suite struct CardAnnotationTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let pixelSize = CGSize(width: 1200, height: 750)
    private let header = CardHeader(symbol: .annotation, title: "Circle what looks wrong")

    private let marks = [
        AnnotationMark(shape: .box, points: [CGPoint(x: 1176, y: 340), CGPoint(x: 612, y: 100)], note: "Overflows"),
        AnnotationMark(shape: .arrow, points: [CGPoint(x: 760, y: 712), CGPoint(x: 990, y: 664)]),
        AnnotationMark(shape: .pen, points: [CGPoint(x: 70, y: 548), CGPoint(x: 120, y: 556)], note: " Too pale \n"),
        AnnotationMark(shape: .text, points: [CGPoint(x: 360, y: 440)], note: "Same grey?"),
    ]

    private func image(width: Int = 60, height: Int = 40) throws -> RowImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return RowImage(try #require(context.makeImage()))
    }

    private func strokes(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .stroke = item { item.frame } else { nil }
        }
    }

    private func fills(_ layout: RowLayout, _ color: NativeColor) -> [CGRect] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let fill) = item, fill == color { frame } else { nil }
        }
    }

    @Test func theImageTakesTheWidthOfTheBodyAndNeverMoreThanItsPixels() {
        Zoom.with(.actualSize) {
            let wide = ConversationLayouts.annotationImageSize(pixelSize: pixelSize, width: width)
            #expect(wide == CGSize(width: 466, height: 291), "as wide as the body, its aspect kept")

            let tall = ConversationLayouts.annotationImageSize(
                pixelSize: CGSize(width: 1170, height: 2532), width: width)
            #expect(tall.height == 360 && tall.width == 166, "no taller than 360 points")

            let icon = ConversationLayouts.annotationImageSize(pixelSize: CGSize(width: 64, height: 48), width: width)
            #expect(icon == CGSize(width: 64, height: 48), "a point a pixel at most")

            let unknown = ConversationLayouts.annotationImageSize(pixelSize: .zero, width: width)
            #expect(unknown == CGSize(width: 466, height: 291), "a box of 16 by 10")

            #expect(ConversationLayouts.annotationPixelBound(wide) == 932, "twice its points")
            #expect(
                ConversationLayouts.annotationEditorHeight(pixelSize: pixelSize, width: width, readingSize: .medium)
                    == 291 + Spacing.s + Size.control)
        }
    }

    @Test func theEditorGrowsWithTheReadingSize() {
        Zoom.with(.actualSize) {
            let heights = ReadingSize.allCases.map {
                ConversationLayouts.annotationEditorHeight(pixelSize: pixelSize, width: width, readingSize: $0)
            }
            #expect(heights == heights.sorted(), "never shorter at a larger reading size")
            #expect(ConversationLayouts.annotationControlHeight(readingSize: .small) == Size.control)
            let font = NativeFont.reading(.text, at: .large)
            let line = ceil(font.ascender - font.descender + font.leading) + Spacing.xxs * 2
            #expect(ConversationLayouts.annotationControlHeight(readingSize: .large) == max(Size.control, line))
        }
    }

    @Test func aPhotoTakenUprightIsMarkedUpAsItShows() throws {
        let stored = CGSize(width: 60, height: 40)
        let turned = CGSize(width: 40, height: 60)
        let pixels = try image(width: 60, height: 40).image

        for (orientation, shows) in [(1, stored), (3, stored), (6, turned), (8, turned)] {
            let data = NSMutableData()
            let destination = try #require(
                CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, pixels, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))

            #expect(
                ConversationLayouts.annotationOrientedSize(stored, data: data as Data) == shows, "\(orientation)")
            let decoded = try #require(RowImage.decode(data as Data, maxPixelSize: 100, mediaType: "image/jpeg"))
            #expect(
                CGSize(width: decoded.image.width, height: decoded.image.height) == shows,
                "the image decodes turned as its marks are placed")
        }
        #expect(ConversationLayouts.annotationOrientedSize(stored, data: nil) == stored, "before the bytes come")
        #expect(ConversationLayouts.annotationOrientedSize(stored, data: Data("no image".utf8)) == stored)
    }

    @Test func aWaitingCardShowsItsImageAndSaysHowToStart() throws {
        let picture = try image()
        let content = AnnotationCardContent(pixelSize: pixelSize, image: picture, invitesMarks: true)

        let body = ConversationLayouts.annotationBody(content, width: width, locale: english)

        let images = body.items.compactMap { item in
            if case .image(let drawn, let frame, _, let fit) = item { (drawn, frame, fit) } else { nil }
        }
        #expect(images.count == 1)
        #expect(images.first?.0 === picture && images.first?.2 == .fit)
        #expect(images.first?.1 == CGRect(origin: .zero, size: CGSize(width: 466, height: 291)))
        #expect(body.texts.map(\.block.text.string) == ["Click the image to mark it up"])
        #expect((body.texts.first?.origin.y ?? 0) > 291, "under the image")
        #expect(body.spokenText == "Click the image to mark it up")
        let french = ConversationLayouts.annotationBody(content, width: width, locale: self.french)
        #expect(french.texts.map(\.block.text.string) == ["Clique sur l’image pour l’annoter"])

        // Before the image arrives, a grey box keeps its room.
        let pending = ConversationLayouts.annotationBody(
            AnnotationCardContent(pixelSize: pixelSize, invitesMarks: true), width: width, locale: english)
        #expect(pending.imageCount == 0 && pending.height == body.height)
        #expect(fills(pending, .fill) == [CGRect(x: 0, y: 0, width: 466, height: 291)])
    }

    @Test func theMarksAreDrawnOnTheImageAndTheirNotesUnderIt() throws {
        let content = AnnotationCardContent(pixelSize: pixelSize, image: try image(), marks: marks, invitesMarks: true)

        let body = ConversationLayouts.annotationBody(content, width: width, locale: english)

        #expect(strokes(body).count == 3, "a box, an arrow and a line; words stroke nothing")
        let scale = 466.0 / 1200
        let box = try #require(strokes(body).first)
        #expect(abs(box.minX - (612 * scale - 1)) < 0.01 && abs(box.maxY - (340 * scale + 1)) < 0.01)
        // The box, the arrow and the line are numbered; the words show themselves, on their label.
        let numbers = body.texts.map(\.block.text.string).filter { Int($0) != nil }
        #expect(numbers == ["1", "2", "3", "1", "3"], "on the image, then before each note")
        #expect(fills(body, .dangerFill).count == 3 + 1 + 2)
        let strings = body.texts.map(\.block.text.string)
        #expect(strings.contains("Same grey?"))
        #expect(!strings.contains("Click the image to mark it up"), "it says how to start only without marks")
        // The notes, trimmed, in the order of their marks, under the image: none for the arrow.
        let notes = body.texts.filter { $0.origin.y > 291 && Int($0.block.text.string) == nil }
        #expect(notes.map(\.block.text.string) == ["Overflows", "Too pale"])
        #expect(body.height == (notes.last.map { $0.origin.y + $0.block.size.height } ?? 0))

        #expect(
            body.spokenText
                == "4 marks\nMark 1, Box, Overflows\nMark 2, Arrow\nMark 3, Pen, Too pale\nMark 4, Text, Same grey?")
        let french = ConversationLayouts.annotationBody(content, width: width, locale: self.french)
        #expect(
            french.spokenText
                == "4 marques\nMarque 1, Cadre, Overflows\nMarque 2, Flèche\nMarque 3, Crayon, Too pale\n"
                + "Marque 4, Texte, Same grey?")
    }

    @Test func theGeometryPlacesTheMarksWithinTheImage() {
        Zoom.with(.actualSize) {
            let geometry = AnnotationGeometry(
                pixelSize: pixelSize, frame: CGRect(x: 0, y: 0, width: 600, height: 375))

            #expect(geometry.point(CGPoint(x: 600, y: 375)) == CGPoint(x: 300, y: 187.5))
            #expect(geometry.pixel(CGPoint(x: 300.3, y: 150)) == CGPoint(x: 601, y: 300), "whole pixels")
            #expect(geometry.pixel(CGPoint(x: -20, y: 900)) == CGPoint(x: 0, y: 750), "kept within the image")

            // The number of a mark at a corner stays whole in the frame.
            let corner = AnnotationMark(shape: .arrow, points: [.zero, CGPoint(x: 100, y: 100)])
            #expect(geometry.badgeCenter(corner) == CGPoint(x: 8, y: 8))
            let box = AnnotationMark(shape: .box, points: [CGPoint(x: 1000, y: 500), CGPoint(x: 500, y: 250)])
            #expect(geometry.badgeCenter(box) == CGPoint(x: 250, y: 125), "on the top left corner of a box")
            #expect(geometry.path(AnnotationMark(shape: .pen, points: [.zero])) == nil, "a line of one point")
            #expect(geometry.badgeCenter(AnnotationMark(shape: .text, points: [.zero])) == nil)

            // An arrow strokes its shaft and its head, which ends on the point it aims at.
            let arrow = AnnotationMark(shape: .arrow, points: [CGPoint(x: 0, y: 375), CGPoint(x: 600, y: 375)])
            let path = geometry.path(arrow)
            #expect(path?.boundingBoxOfPath.maxX == 300)
            #expect((path?.boundingBoxOfPath.height ?? 0) > 0, "its head spreads around the shaft")

            // Words near the right edge move left to keep room.
            let words = AnnotationMark(shape: .text, points: [CGPoint(x: 1180, y: 740)], note: "Here")
            let placement = geometry.textPlacement(words)
            #expect(placement?.origin.x == 480 && placement?.wordsWidth == 112)
            let frame = geometry.textFrame(words, size: CGSize(width: 40, height: 16))
            #expect(frame == CGRect(x: 480, y: 355, width: 48, height: 20), "moved up within the image")
        }
    }

    @Test func aWaitingCardCancelsOrSendsItsMarks() throws {
        let buttons = ConversationLayouts.annotationButtons(hasMarks: true, locale: english)

        #expect(buttons == [CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary)])
        #expect(ConversationLayouts.annotationButtons(hasMarks: false, locale: english).map(\.isEnabled) == [false])
        func layout(hasMarks: Bool) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: .waiting(decline: .cancel(locale: english)), isOpen: false, isSending: false,
                buttons: ConversationLayouts.annotationButtons(hasMarks: hasMarks, locale: english), actions: [],
                width: 512, locale: english
            ) {
                ConversationLayouts.annotationBody(
                    AnnotationCardContent(pixelSize: pixelSize, invitesMarks: true), width: $0, locale: english)
            }
        }
        let marked = layout(hasMarks: true)
        let cancel = try #require(marked.hits.first { $0.action == .command(CardCommand.decline) })
        let send = try #require(marked.hits.first { $0.action == .command(CardCommand.answer) })
        #expect(cancel.label == "Cancel", "Cancel declines at once")
        #expect(cancel.frame.maxX < send.frame.minX && send.label == "Send")
        let empty = layout(hasMarks: false)
        #expect(empty.hits.first { $0.action == .command(CardCommand.answer) } == nil, "nothing to send yet")
        #expect(empty.texts.contains { $0.block.text.string == "Send" }, "dimmed, not gone")
        #expect(ConversationLayouts.annotationButtons(hasMarks: true, locale: french).map(\.title) == ["Envoyer"])
        #expect(ConversationLayouts.annotationActivateLabel(locale: english) == "Mark up the image")
        #expect(ConversationLayouts.annotationActivateLabel(locale: french) == "Annoter l’image")
    }

    @Test func anAnsweredCardSaysHowManyMarks() {
        #expect(ConversationLayouts.annotationSummary(markCount: 1, locale: english) == "1 mark")
        #expect(ConversationLayouts.annotationSummary(markCount: 3, locale: english) == "3 marks")
        #expect(ConversationLayouts.annotationSummary(markCount: 1, locale: french) == "1 marque")
        #expect(ConversationLayouts.annotationSummary(markCount: 3, locale: french) == "3 marques")

        let summary = ConversationLayouts.annotationSummary(markCount: 3, locale: english)
        let line = ConversationLayouts.card(
            header: header, state: .answered(summary: summary, time: "14:02"), isOpen: false, isSending: false,
            buttons: [], actions: [], width: 512, locale: english
        ) {
            ConversationLayouts.annotationBody(AnnotationCardContent(pixelSize: pixelSize), width: $0, locale: english)
        }
        #expect(line.height == ConversationLayouts.cardHeaderHeight, "folded into one line")
        #expect(line.texts.map(\.block.text.string) == ["Circle what looks wrong", "· 3 marks", "14:02"])
    }

    @Test func everyToolHasAnEnglishAndAFrenchName() {
        let shapes = AnnotationShape.allCases
        #expect(shapes == [.box, .arrow, .pen, .text])

        #expect(shapes.map { $0.title(locale: english) } == ["Box", "Arrow", "Pen", "Text"])
        #expect(shapes.map { $0.title(locale: french) } == ["Cadre", "Flèche", "Crayon", "Texte"])
        #expect(
            shapes.map { $0.hint(locale: english) } == [
                "Drag to frame a zone", "Drag to point at a place", "Drag to draw", "Click where the words go",
            ])
        #expect(
            shapes.map { $0.hint(locale: french) } == [
                "Glisse pour encadrer une zone", "Glisse pour montrer un endroit", "Glisse pour dessiner",
                "Clique là où vont les mots",
            ])
        #expect(ConversationLayouts.annotationMarkName(2, locale: french) == "Marque 2")
    }

    @Test func twoContentsAreTheSameWhenTheyDrawTheSame() throws {
        let picture = try image()
        let content = AnnotationCardContent(pixelSize: pixelSize, image: picture, marks: marks)

        #expect(content == AnnotationCardContent(pixelSize: pixelSize, image: picture, marks: marks))
        #expect(
            content.hashValue == AnnotationCardContent(pixelSize: pixelSize, image: picture, marks: marks).hashValue)
        #expect(
            content != AnnotationCardContent(pixelSize: pixelSize, image: try image(), marks: marks), "another image")
        #expect(content != AnnotationCardContent(pixelSize: pixelSize, image: picture, marks: Array(marks.dropLast())))
        #expect(marks[0] != AnnotationMark(shape: .box, points: marks[0].points), "another note")
    }
}
