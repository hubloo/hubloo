import AppKit
import DesignSystem
import Foundation
import ImageIO
import Testing

@testable import Chat
@testable import Kit

/// The annotation card: its image as it shows, the editor it hosts once activated, the marks the
/// editor hands it, the answer it sends, and the line it folds into.
extension CardRowsTests {
    /// A card of `annotate_image` asking the user to mark up a screenshot, waiting for the user.
    static let screenshot = Hubloo_V1_Card.with {
        $0.cardID = "crd_5"
        $0.toolName = "annotate_image"
        $0.title = "Circle what looks wrong"
        $0.fallbackText = "Circle what looks wrong\nImage: shots/dashboard.png"
        $0.symbol = "pencil.tip.crop.circle"
        $0.state = .waiting
        $0.assets = [
            .with {
                $0.assetID = "ast_shot"
                $0.mediaType = "image/png"
                $0.width = 1200
                $0.height = 750
                $0.name = "dashboard.png"
            }
        ]
        $0.annotation = .with {
            $0.assetID = "ast_shot"
            $0.path = "shots/dashboard.png"
        }
    }

    /// The marks of an answer: a box with a note, an arrow without one, and words.
    static let annotationAnswer = Hubloo_V1_AnnotationAnswer.with {
        $0.marks = [
            .with {
                $0.shape = .box
                $0.points = [point(612, 100), point(1176, 340)]
                $0.note = "Overflows its card"
            },
            .with {
                $0.shape = .arrow
                $0.points = [point(760, 712), point(990, 664)]
            },
            .with {
                $0.shape = .text
                $0.points = [point(360, 440)]
                $0.note = "Same grey?"
            },
        ]
    }

    static func point(_ left: Int32, _ top: Int32) -> Hubloo_V1_AnnotationPoint {
        .with {
            $0.x = left
            $0.y = top
        }
    }

    /// The bytes of a JPEG of 60 by 40 pixels whose orientation says to turn it as given.
    static func jpeg(orientation: Int) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, pixels, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func anAnnotationMapsItsImageAsItShowsAndItsMarks() throws {
        #expect(CardRows.annotationPixelSize(Self.screenshot, assets: CardAssets()) == CGSize(width: 1200, height: 750))
        var unmeasured = Self.screenshot
        unmeasured.assets = []
        #expect(CardRows.annotationPixelSize(unmeasured, assets: CardAssets()) == .zero, "no asset, no size")
        var photo = Self.screenshot
        photo.assets[0].width = 60
        photo.assets[0].height = 40
        let upright = CardAssets(ready: ["ast_shot": try Self.jpeg(orientation: 6)])
        let level = CardAssets(ready: ["ast_shot": try Self.jpeg(orientation: 1)])
        #expect(CardRows.annotationPixelSize(photo, assets: upright) == CGSize(width: 40, height: 60), "turned")
        #expect(CardRows.annotationPixelSize(photo, assets: level) == CGSize(width: 60, height: 40))

        var answer = Self.annotationAnswer
        answer.marks.append(.with { $0.shape = .UNRECOGNIZED(9) })
        answer.marks.append(.with { $0.shape = .unspecified })
        let marks = CardRows.annotationMarks(answer)

        #expect(
            marks == [
                AnnotationMark(
                    shape: .box, points: [CGPoint(x: 612, y: 100), CGPoint(x: 1176, y: 340)],
                    note: "Overflows its card"),
                AnnotationMark(shape: .arrow, points: [CGPoint(x: 760, y: 712), CGPoint(x: 990, y: 664)]),
                AnnotationMark(shape: .text, points: [CGPoint(x: 360, y: 440)], note: "Same grey?"),
            ], "a shape the app does not know is left out")
        #expect(CardRows.annotationProtoMarks(marks) == Self.annotationAnswer.marks, "and back")
        let rounded = CardRows.annotationProtoMarks([
            AnnotationMark(shape: .pen, points: [CGPoint(x: 10.6, y: 3.2), CGPoint(x: 9e12, y: -9e12)])
        ])
        #expect(rounded.first?.points == [Self.point(11, 3), Self.point(.max, .min)], "whole pixels, never a trap")
    }

    @Test func aWaitingAnnotationShowsItsImageThenHostsTheEditor() throws {
        let laid = cardLayout(Self.screenshot)

        #expect(texts(laid).contains("Click the image to mark it up"))
        #expect(!texts(laid).contains(Self.screenshot.fallbackText), "its image, not its fallback")
        let activate = try #require(hit(CardCommand.activate, in: laid))
        #expect(activate.frame.width > 400 && activate.label == "Mark up the image", "a click on the image")
        let cancel = try #require(hit(CardCommand.decline, in: laid))
        #expect(cancel.label == "Cancel")
        #expect(hit(CardCommand.declineWithReason, in: laid) == nil, "Cancel declines at once")
        #expect(hit(CardCommand.answer, in: laid) == nil && texts(laid).contains("Send"), "Send waits for a mark")
        #expect(laid.slots.isEmpty)

        let large = CardContext(readingSize: .large)
        let active = CardRows.layout(
            Self.entry(Self.screenshot), state: CardRowState(isActive: true), context: large, width: 500,
            locale: Self.english)

        let slot = try #require(active.slots.first)
        #expect(slot.key == CardCommand.slot("itm_1"))
        #expect(
            slot.frame.height
                == ConversationLayouts.annotationEditorHeight(
                    pixelSize: CGSize(width: 1200, height: 750), width: slot.frame.width, readingSize: .large),
            "sized at the reading size of the conversation")
        #expect(!texts(active).contains("Click the image to mark it up"), "the editor says how to draw")
        #expect(hit(CardCommand.activate, in: active) == nil)
        #expect(CardRows.hostedView(Self.entry(Self.screenshot), state: CardRowState(), context: CardContext()) != nil)
    }

    @Test func theEditorHandsItsMarksToTheCardWhichSendsThem() async throws {
        let (model, _) = model()
        let entry = Self.entry(Self.screenshot)
        await model.perform(card: CardCommand.answer, on: entry)
        #expect(commands.cards.isEmpty, "no mark, nothing to send")

        let drawn =
            CardRows.annotationMarks(Self.annotationAnswer) + [
                AnnotationMark(shape: .text, points: [CGPoint(x: 20, y: 20)], note: "  \n")
            ]
        await model.cardContext(for: entry).perform(CardRows.annotationCommand(drawn))

        let state = model.cardState(entry.id)
        #expect(CardRows.annotationMarks(state, of: entry.card) == drawn, "every mark, words left empty too")
        let laid = cardLayout(Self.screenshot, state: state)
        #expect(laid.texts.contains { $0.block.text.string == "Overflows its card" })
        #expect(hit(CardCommand.answer, in: laid)?.label == "Send", "Send takes the marks")
        var kept = state
        let again = await CardRows.performAnnotation(
            CardRows.annotationCommand(drawn), entry: entry, state: &kept, context: CardContext())
        let other = await CardRows.performAnnotation(CardKey.return, entry: entry, state: &kept, context: CardContext())
        #expect(!again, "the same marks change nothing")
        #expect(!other && kept == state, "it takes no key")

        await model.perform(card: CardCommand.answer, on: entry)
        #expect(
            commands.cards == [.answer(cardID: "crd_5", answer: .with { $0.annotation = Self.annotationAnswer })],
            "the words left empty are not sent")
    }

    @Test func theMarksOfAnotherImageAreNotRead() async {
        let entry = Self.entry(Self.screenshot)
        var state = CardRowState()
        let drawn = CardRows.annotationMarks(Self.annotationAnswer)
        _ = await CardRows.performAnnotation(
            CardRows.annotationCommand(drawn), entry: entry, state: &state, context: CardContext())
        var replaced = Self.screenshot
        replaced.assets[0].assetID = "ast_other"
        replaced.annotation.assetID = "ast_other"

        #expect(CardRows.annotationMarks(state, of: Self.screenshot) == drawn)
        #expect(CardRows.annotationMarks(state, of: replaced).isEmpty, "a card replaced with another image")
        #expect(CardRows.annotationAnswer(for: Self.entry(replaced), state: state, context: CardContext()) == nil)
    }

    @Test func anAnnotationSendsNoMoreMarksThanTheServiceTakes() {
        let many = (0..<25).map { index in
            AnnotationMark(shape: .box, points: [CGPoint(x: index, y: 0), CGPoint(x: index + 10, y: 10)])
        }
        let key = CardRows.annotationMarksKey(Self.screenshot)
        let json = String(CardRows.annotationCommand(many).dropFirst(CardRows.annotationMarksCommand.count))
        let state = CardRowState(element: [key: json])

        let answer = CardRows.annotationAnswer(for: Self.entry(Self.screenshot), state: state, context: CardContext())

        #expect(answer?.annotation.marks.count == AnnotationLimits.marks)
        let unreadable = CardRowState(element: [key: "{"])
        #expect(CardRows.annotationMarks(unreadable, of: Self.screenshot).isEmpty, "marks it cannot read are none")
        #expect(
            CardRows.annotationAnswer(for: Self.entry(Self.screenshot), state: unreadable, context: CardContext())
                == nil)
    }

    @Test func aSettledAnnotationSaysHowManyMarksAndOpensOnThem() async {
        var answered = Self.screenshot
        answered.state = .answered
        answered.answer = .with { $0.annotation = Self.annotationAnswer }
        let entry = Self.entry(answered)

        let line = cardLayout(answered)
        let opened = cardLayout(answered, state: CardRowState(isOpen: true, isActive: true))

        #expect(line.height == ConversationLayouts.cardHeaderHeight, "folded into its line")
        #expect(texts(line).contains("· 3 marks"))
        #expect(hit(CardCommand.answer, in: line) == nil && hit(CardCommand.decline, in: line) == nil)
        #expect(texts(opened).contains("Overflows its card") && texts(opened).contains("Same grey?"))
        #expect(opened.slots.isEmpty && hit(CardCommand.activate, in: opened) == nil, "no editor once answered")
        #expect(!texts(opened).contains("Click the image to mark it up") && !texts(opened).contains("Send"))
        #expect(CardRows.hostedView(entry, state: CardRowState(), context: CardContext()) == nil)
        var state = CardRowState()
        let changed = await CardRows.performAnnotation(
            CardRows.annotationCommand([]), entry: entry, state: &state, context: CardContext())
        #expect(!changed && state == CardRowState(), "an answered card keeps no more marks")
    }
}
