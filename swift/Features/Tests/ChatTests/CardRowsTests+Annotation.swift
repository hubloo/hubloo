import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The annotation card: its image and the size the service measured, the editor it hosts once
/// activated, the marks it keeps while it waits, the answer it sends, and the line it folds into.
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

    @Test func anAnnotationMapsItsImageAndItsMarks() {
        #expect(CardRows.annotationPixelSize(Self.screenshot) == CGSize(width: 1200, height: 750))
        var unmeasured = Self.screenshot
        unmeasured.assets = []
        #expect(CardRows.annotationPixelSize(unmeasured) == .zero, "no asset, no size")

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
        #expect(activate.frame.width > 400, "a click anywhere on the image opens the editor")
        let send = try #require(hit(CardCommand.answer, in: laid))
        let cancel = try #require(hit(CardCommand.decline, in: laid))
        #expect(send.label == "Send" && cancel.label == "Cancel")
        #expect(hit(CardCommand.declineWithReason, in: laid) == nil, "Cancel declines at once")
        #expect(laid.slots.isEmpty)

        let active = cardLayout(Self.screenshot, state: CardRowState(isActive: true))

        let slot = try #require(active.slots.first)
        #expect(slot.key == CardCommand.slot("itm_1"))
        let bodyWidth = slot.frame.width
        #expect(
            slot.frame.height
                == ConversationLayouts.annotationEditorHeight(
                    pixelSize: CGSize(width: 1200, height: 750), width: bodyWidth))
        #expect(!texts(active).contains("Click the image to mark it up"), "the editor says how to draw")
        #expect(hit(CardCommand.activate, in: active) == nil && hit(CardCommand.answer, in: active) != nil)
        #expect(CardRows.hostedView(Self.entry(Self.screenshot), state: CardRowState(), context: CardContext()) != nil)
    }

    @Test func theAnnotationKeepsTheMarksOfItsEditorAndSendsThem() async throws {
        let (model, _) = model()
        let entry = Self.entry(Self.screenshot)
        await model.perform(card: CardCommand.answer, on: entry)
        #expect(commands.cards.isEmpty, "no mark, nothing to send")

        let drawn =
            CardRows.annotationMarks(Self.annotationAnswer) + [
                AnnotationMark(shape: .text, points: [CGPoint(x: 20, y: 20)], note: "  \n")
            ]
        await model.perform(card: CardRows.annotationCommand(drawn), on: entry)

        let state = model.cardState(entry.id)
        #expect(CardRows.annotationMarks(state) == drawn, "the card keeps every mark, words left empty too")
        #expect(
            cardLayout(Self.screenshot, state: state).texts.contains { $0.block.text.string == "Overflows its card" })
        var kept = state
        let again = await CardRows.performAnnotation(
            CardRows.annotationCommand(drawn), entry: entry, state: &kept, context: CardContext())
        let other = await CardRows.performAnnotation("card/other", entry: entry, state: &kept, context: CardContext())
        #expect(!again, "the same marks change nothing")
        #expect(!other && kept == state)

        await model.perform(card: CardCommand.answer, on: entry)
        #expect(
            commands.cards == [.answer(cardID: "crd_5", answer: .with { $0.annotation = Self.annotationAnswer })],
            "the words left empty are not sent")
    }

    @Test func anAnnotationSendsNoMoreMarksThanTheServiceTakes() {
        let many = (0..<25).map { index in
            AnnotationMark(shape: .box, points: [CGPoint(x: index, y: 0), CGPoint(x: index + 10, y: 10)])
        }
        let json = String(CardRows.annotationCommand(many).dropFirst(CardRows.annotationMarksCommand.count))
        let state = CardRowState(element: [CardRows.annotationMarksKey: json])

        let answer = CardRows.annotationAnswer(for: Self.entry(Self.screenshot), state: state, context: CardContext())

        #expect(answer?.annotation.marks.count == AnnotationLimits.marks)
        let unreadable = CardRowState(element: [CardRows.annotationMarksKey: "{"])
        #expect(CardRows.annotationMarks(unreadable).isEmpty, "marks it cannot read are none")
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
        #expect(!texts(opened).contains("Click the image to mark it up"))
        #expect(CardRows.hostedView(entry, state: CardRowState(), context: CardContext()) == nil)
        var state = CardRowState()
        let changed = await CardRows.performAnnotation(
            CardRows.annotationCommand([]), entry: entry, state: &state, context: CardContext())
        #expect(!changed && state == CardRowState(), "an answered card keeps no more marks")
    }
}
