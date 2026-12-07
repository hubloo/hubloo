import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The choice card: its options mapped onto the choice of the design system, how a click or a key
/// picks them, how a card of several and the answer in the words of the user are sent, and the line
/// it folds into.
extension CardRowsTests {
    /// A card of `ask_choice` of options, waiting for the user, its id cardID.
    static func choice(
        _ cardID: String, multiple: Bool = false, allowOther: Bool = false, previews: [String] = []
    ) -> Hubloo_V1_Card {
        .with {
            $0.cardID = cardID
            $0.toolName = "ask_choice"
            $0.title = "Where should the compaction run?"
            $0.fallbackText = "1. In the service\n2. In the runner\n3. Only when asked"
            $0.symbol = "questionmark.circle"
            $0.state = .waiting
            $0.choice = .with {
                $0.options = ["In the service", "In the runner", "Only when asked"].enumerated().map { index, label in
                    .with {
                        $0.label = label
                        $0.detail = index == 0 ? "It sees every session." : ""
                        $0.recommended = index == 0
                        $0.previewAssetID = previews.indices.contains(index) ? previews[index] : ""
                    }
                }
                $0.multiple = multiple
                $0.allowOther = allowOther
            }
        }
    }

    /// The answer that picks the options at positions and writes other.
    static func picked(_ positions: [Int32], other: String = "") -> Hubloo_V1_CardAnswer {
        .with {
            $0.choice = .with {
                $0.picked = positions
                $0.other = other
            }
        }
    }

    @Test func aChoiceMapsItsOptionsAndItsPreviewsOntoTheDesignSystem() async throws {
        let card = Self.choice("crd_c1", allowOther: true, previews: ["ast_1", "ast_2", "ast_3"])
        let context = CardContext(
            machineID: "m", sessionID: "ses_1",
            assets: CardAssets(ready: ["ast_1": try Self.png(), "ast_3": Data("no image".utf8)], failed: ["ast_2"]))
        let entry = Self.entry(card)

        // Laid out off the main thread, as the chat lays rows out, an image decodes at once; on it,
        // the image comes with a later layout.
        let content = await Task.detached {
            CardRows.choiceContent(entry, state: CardRowState(), context: context, width: 500)
        }.value

        #expect(content.options.map(\.label) == ["In the service", "In the runner", "Only when asked"])
        #expect(content.options.map(\.detail) == ["It sees every session.", nil, nil])
        #expect(content.options.map(\.recommended) == [true, false, false])
        guard case .image = content.options[0].preview else {
            Issue.record("the preview fetched is no image: \(String(describing: content.options[0].preview))")
            return
        }
        #expect(content.options[1].preview == .missing, "its fetch failed")
        #expect(content.options[2].preview == .loading, "bytes that do not decode, until the chat tells them so")
        let told = CardContext(
            machineID: "m", sessionID: "ses_1",
            assets: CardAssets(ready: ["ast_3": Data("no image".utf8)], undecodable: ["ast_3"]))
        let undecodable = CardRows.choiceContent(entry, state: CardRowState(), context: told, width: 500)
        #expect(undecodable.options[2].preview == .missing, "bytes the chat tells undecodable draw as never fetched")
        let coming = CardRows.choiceContent(Self.entry(card), state: CardRowState(), context: CardContext(), width: 500)
        #expect(coming.options.map(\.preview) == [.loading, .loading, .loading])
        #expect(content.isWaiting && !content.multiple && content.picked.isEmpty)
        #expect(content.other == .field(entryID: "itm_1", isActive: false))
        let without = CardRows.choiceContent(
            Self.entry(Self.choice("crd_c1")), state: CardRowState(isActive: true), context: context, width: 500)
        #expect(without.other == .none && without.options.allSatisfy { $0.preview == nil })
    }

    @Test func aClickOnAnOptionAnswersACardOfOneAtOnce() async throws {
        let card = Self.choice("crd_c2")
        let laid = cardLayout(card)

        #expect(texts(laid).contains("In the service · Recommended") && texts(laid).contains("In the runner"))
        #expect(!texts(laid).contains(card.fallbackText), "its options, not its fallback")
        let pick = try #require(hit(ChoiceCardContent.pickCommand(1), in: laid))
        #expect(pick.label == "In the runner")
        #expect(try #require(hit(CardCommand.decline, in: laid)).label == "Dismiss")
        #expect(hit(CardCommand.declineWithReason, in: laid) == nil, "dismissing never asks why")
        #expect(hit(CardCommand.answer, in: laid) == nil, "no button to send: the option answers")

        let (model, _) = model()
        let entry = Self.entry(card)
        await model.perform(card: ChoiceCardContent.pickCommand(1), on: entry)
        #expect(commands.cards == [.answer(cardID: "crd_c2", answer: Self.picked([1]))])
        #expect(model.cardState(entry.id) == CardRowState(), "nothing kept: the card is answered")

        await model.perform(card: CardCommand.decline, on: entry)
        #expect(commands.cards.last == .decline(cardID: "crd_c2", comment: ""), "dismissed at once")
        await model.perform(card: ChoiceCardContent.pickCommand(7), on: entry)
        await model.perform(card: "card/choice/pick/x", on: entry)
        #expect(commands.cards.count == 2, "a pick of no option sends nothing")
    }

    @Test func aCardOfSeveralChecksItsOptionsThenSendsThem() async throws {
        let card = Self.choice("crd_c3", multiple: true)
        let (model, _) = model()
        let entry = Self.entry(card)

        #expect(hit(CardCommand.answer, in: cardLayout(card)) == nil, "Send is grey until an option is checked")
        await model.perform(card: CardCommand.answer, on: entry)
        #expect(commands.cards.isEmpty, "nothing checked, nothing sent")
        await model.perform(card: ChoiceCardContent.pickCommand(2), on: entry)
        await model.perform(card: ChoiceCardContent.pickCommand(0), on: entry)
        await model.perform(card: ChoiceCardContent.pickCommand(1), on: entry)
        await model.perform(card: ChoiceCardContent.pickCommand(1), on: entry)
        #expect(commands.cards.isEmpty, "a click checks, it sends nothing")
        let state = model.cardState(entry.id)
        #expect(CardRows.choicePicked(state, count: 3) == [0, 2])

        let laid = cardLayout(card, state: state)
        #expect(try #require(hit(ChoiceCardContent.pickCommand(2), in: laid)).label == "Only when asked, checked")
        #expect(try #require(hit(CardCommand.answer, in: laid)).label == "Send")

        await model.perform(card: CardCommand.answer, on: entry)
        #expect(commands.cards == [.answer(cardID: "crd_c3", answer: Self.picked([0, 2]))], "in the order of the card")
    }

    @Test func theAnswerInTheWordsOfTheUserIsSentWithWhatIsChecked() async throws {
        let card = Self.choice("crd_c4", multiple: true, allowOther: true)
        let (model, _) = model()
        let entry = Self.entry(card)
        let context = model.cardContext(for: entry)

        #expect(try #require(hit(CardCommand.activate, in: cardLayout(card))).label == "Other answer…")
        #expect(CardRows.choiceView(entry, state: CardRowState(), context: context) == nil, "a line until clicked")
        await model.perform(card: CardCommand.activate, on: entry)
        #expect(model.cardState(entry.id).isActive)
        #expect(CardRows.choiceView(entry, state: model.cardState(entry.id), context: context) != nil)
        #expect(cardLayout(card, state: model.cardState(entry.id)).slots.map(\.key) == [CardCommand.slot(entry.id)])

        // The field writes what the user types into the state of the card, which "Send" reads.
        await model.perform(card: CardRows.choiceOtherCommand("  and the screenshots \n"), on: entry)
        #expect(model.cardState(entry.id).element[CardRows.choiceOtherKey] == "  and the screenshots \n")
        #expect(hit(CardCommand.answer, in: cardLayout(card, state: model.cardState(entry.id))) != nil)
        await model.perform(card: ChoiceCardContent.pickCommand(1), on: entry)
        await model.perform(card: CardCommand.answer, on: entry)

        #expect(
            commands.cards == [.answer(cardID: "crd_c4", answer: Self.picked([1], other: "and the screenshots"))])
    }

    @Test func theKeysOfTheCardPickAndSendAsClicksDo() async {
        let (model, _) = model()
        let several = Self.entry(Self.choice("crd_c8", multiple: true))
        await model.perform(card: CardKey.digit(3), on: several)
        await model.perform(card: CardKey.digit(1), on: several)
        await model.perform(card: CardKey.digit(9), on: several)
        await model.perform(card: CardKey.digit(0), on: several)
        #expect(commands.cards.isEmpty, "a digit checks, it sends nothing")
        #expect(CardRows.choicePicked(model.cardState(several.id), count: 3) == [0, 2], "no option 9, nor 0")
        await model.perform(card: CardKey.return, on: several)
        #expect(commands.cards == [.answer(cardID: "crd_c8", answer: Self.picked([0, 2]))])

        let one = Self.entry(Self.choice("crd_c9"), id: "itm_9")
        await model.perform(card: CardKey.return, on: one)
        #expect(commands.cards.count == 1, "Return picks nothing on a card of one")
        await model.perform(card: CardKey.digit(2), on: one)
        #expect(commands.cards.last == .answer(cardID: "crd_c9", answer: Self.picked([1])))
    }

    @Test func aCardOfOneSendsTheAnswerWrittenAlone() throws {
        var card = Self.choice("crd_c5", allowOther: true)
        let context = CardContext(machineID: "m", sessionID: "ses_c5")
        let entry = Self.entry(card)
        let written = CardRowState(isActive: true, element: [CardRows.choiceOtherKey: "Neither, ask me later"])

        #expect(CardRows.choiceAnswer(for: entry, state: CardRowState(isActive: true), context: context) == nil)
        #expect(hit(CardCommand.answer, in: cardLayout(card, state: CardRowState(isActive: true))) == nil)
        #expect(
            CardRows.choiceAnswer(for: entry, state: written, context: context)
                == Self.picked([], other: "Neither, ask me later"))
        #expect(try #require(hit(CardCommand.answer, in: cardLayout(card, state: written))).label == "Send")
        // A card that takes no answer of the words of the user sends none, whatever its state holds.
        card.choice.allowOther = false
        #expect(CardRows.choiceAnswer(for: Self.entry(card), state: written, context: context) == nil)
        #expect(CardRows.choiceAnswer(card.choice, picked: [1], other: "x") == nil, "a card of one sends no check")
    }

    @Test func anAnsweredChoiceFoldsIntoWhatWasPicked() async {
        var answered = Self.choice("crd_c6", multiple: true, allowOther: true)
        answered.state = .answered
        answered.answer = Self.picked([2, 0, 9], other: " Screenshots too ")
        var typed = answered
        typed.answer = .with { $0.text = "Neither" }
        var dismissed = answered
        dismissed.state = .declined
        dismissed.answer = Hubloo_V1_CardAnswer()

        let line = cardLayout(answered)

        #expect(line.height == ConversationLayouts.cardHeaderHeight, "folded into its line")
        #expect(texts(line).contains("· In the service, Only when asked, and Screenshots too"))
        #expect(texts(cardLayout(typed)).contains("· Neither"), "an answer typed in the composer says itself")
        #expect(hit(ChoiceCardContent.pickCommand(0), in: line) == nil && hit(CardCommand.decline, in: line) == nil)
        #expect(cardLayout(dismissed).height == ConversationLayouts.cardHeaderHeight)
        let opened = cardLayout(answered, state: CardRowState(isOpen: true))
        #expect(texts(opened).contains("Screenshots too") && texts(opened).contains("In the runner"))
        #expect(!opened.hits.contains { $0.action == .command(ChoiceCardContent.pickCommand(1)) })

        let (model, _) = model()
        await model.perform(card: ChoiceCardContent.pickCommand(1), on: Self.entry(answered))
        await model.perform(card: CardRows.choiceOtherCommand("late"), on: Self.entry(answered))
        #expect(commands.cards.isEmpty, "a settled card takes no pick")
        #expect(model.cardState(Self.entry(answered).id) == CardRowState(), "nor a word")
    }

    @Test func aChoiceWithoutOptionsDrawsItsFallbackAndStillDismisses() throws {
        var card = Self.choice("crd_c7")
        card.choice.options = []

        let laid = cardLayout(card)

        #expect(texts(laid).contains(card.fallbackText))
        #expect(try #require(hit(CardCommand.decline, in: laid)).label == "Dismiss")
    }
}
