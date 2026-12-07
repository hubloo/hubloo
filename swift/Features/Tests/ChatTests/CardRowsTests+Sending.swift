import DesignSystem
import FeatureTesting
import Testing

@testable import Chat
@testable import Kit

/// A card whose answer, decline or action is on its way: its buttons grey until it went.
extension CardRowsTests {
    @Test func aCardShowsItsAnswerOnItsWayUntilItGoes() async {
        let (model, _) = model()
        let entry = Self.entry(Self.approval)
        var laidAgain: [String] = []
        model.didToggleDetail = { laidAgain.append($0) }
        commands.holdsNextCard = true

        let answer = Task { await model.perform(card: CardCommand.answer, on: entry) }
        await eventually("the answer goes") { commands.cards.count == 1 }
        #expect(model.cardsSending == ["crd_1"])
        #expect(laidAgain == [entry.id], "the card greys its buttons as the answer goes")

        commands.releaseCards()
        await answer.value
        #expect(model.cardsSending.isEmpty)
        #expect(laidAgain == [entry.id, entry.id], "and lights them again once it went")
    }

    @Test func aCardWhoseAnswerGoesOffersNoButton() {
        var sending = CardRowState()
        sending.isSending = true

        #expect(hit(CardCommand.answer, in: cardLayout(Self.approval)) != nil)
        #expect(hit(CardCommand.answer, in: cardLayout(Self.approval, state: sending)) == nil)
        #expect(hit(CardCommand.declineWithReason, in: cardLayout(Self.approval, state: sending)) == nil)
    }
}
