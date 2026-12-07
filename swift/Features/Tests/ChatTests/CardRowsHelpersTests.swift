import DesignSystem
import Foundation
import SwiftProtobuf
import Testing

@testable import Chat
@testable import Kit

/// The helpers every element of a card draws with: where a card stands, the times it writes, its
/// footer, the emphasis of its buttons and what VoiceOver reads of it.
@MainActor
@Suite struct CardRowsHelpersTests {
    static let english = Locale(identifier: "en_US")
    /// Half past noon on a day of the tests, in the time zone of the Mac.
    static let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12, minute: 30))

    static func entry(_ state: Hubloo_V1_CardState, answer: Hubloo_V1_CardAnswer? = nil, at date: Date? = nil)
        -> CardEntry
    {
        CardEntry(
            id: "itm_1", sessionID: "ses_1",
            card: .with {
                $0.cardID = "crd_1"
                $0.title = "Push the branch?"
                $0.fallbackText = "Push feat/cards to origin."
                $0.state = state
                if let answer { $0.answer = answer }
                if let date { $0.answerTime = Google_Protobuf_Timestamp(date: date) }
            })
    }

    @Test func aCardStandsAsItsStateSays() throws {
        let date = try #require(Self.noon)
        let time = CardRows.time(date, locale: Self.english)
        let state = { (entry: CardEntry, summary: String) in
            CardRows.displayState(entry, summary: summary, locale: Self.english)
        }

        #expect(state(Self.entry(.waiting), "") == .waiting)
        #expect(state(Self.entry(.shown), "") == .shown)
        #expect(state(Self.entry(.unspecified), "") == .shown)
        let typed = Hubloo_V1_CardAnswer.with { $0.text = "ship it" }
        #expect(
            state(Self.entry(.answered, answer: typed, at: date), "Approved")
                == .answered(summary: "ship it", time: time),
            "an answer typed in the composer says itself")
        let approved = Hubloo_V1_CardAnswer.with { $0.approval = .init() }
        #expect(
            state(Self.entry(.answered, answer: approved, at: date), "Approved")
                == .answered(summary: "Approved", time: time))
        #expect(state(Self.entry(.answered, answer: approved), "Approved") == .answered(summary: "Approved", time: ""))
        #expect(state(Self.entry(.declined, at: date), "") == .declined(comment: nil, time: time))
        let why = Hubloo_V1_CardAnswer.with { $0.comment = "not now" }
        #expect(state(Self.entry(.declined, answer: why, at: date), "") == .declined(comment: "not now", time: time))
        #expect(state(Self.entry(.cancelled, at: date), "") == .cancelled(time: time))
        #expect(state(Self.entry(.lost, at: date), "") == .lost(time: time))
    }

    @Test func aSettledCardWritesTheHourOfTodayAndTheDayBefore() throws {
        let date = try #require(Self.noon)

        let today = CardRows.time(date, locale: Self.english, now: date.addingTimeInterval(60))
        let before = CardRows.time(date, locale: Self.english, now: date.addingTimeInterval(2 * 86_400))

        #expect(today.contains("12:30") && !today.contains("Dec"), "today: the hour alone")
        #expect(before.contains("12:30") && before.contains("Dec") && before.contains("7"), "before: the day too")
    }

    @Test func theFooterHoldsTheDeclineThenTheButtonsOfTheAgent() {
        let bare = Self.entry(.waiting)
        #expect(CardRows.actionsFooter(bare) == nil, "a card without a button has no footer")
        let cancel = CardDecline.cancel(locale: Self.english)
        #expect(CardRows.actionsFooter(bare, decline: cancel) == CardFooter(decline: cancel, buttons: []))

        let migration = CardEntry(id: "itm_2", sessionID: "ses_1", card: CardRowsTests.migration)
        #expect(
            CardRows.actionsFooter(migration)
                == CardFooter(
                    decline: nil,
                    buttons: [
                        CardFooterButton(title: "Pause", command: CardCommand.act("pause"), style: .secondary),
                        CardFooterButton(title: "Drop the table", command: CardCommand.act("drop"), style: .danger),
                    ]))
    }

    @Test func aButtonTakesTheEmphasisTheAgentAskedFor() {
        #expect(CardRows.buttonStyle(.primary) == .primary)
        #expect(CardRows.buttonStyle(.destructive) == .danger)
        #expect(CardRows.buttonStyle(.secondary) == .secondary)
        #expect(CardRows.buttonStyle(.unspecified) == .secondary)
    }

    @Test func voiceOverReadsTheTitleWhereTheCardStandsAndItsText() {
        let waiting = CardRows.accessibilityText(Self.entry(.waiting), locale: Self.english)
        #expect(waiting.hasPrefix("Push the branch?"))
        #expect(waiting.contains("waiting for your answer"))
        #expect(waiting.hasSuffix("\nPush feat/cards to origin."))

        var card = Self.entry(.shown).card
        card.fallbackText = ""
        let bare = CardEntry(id: "itm_1", sessionID: "ses_1", card: card)
        #expect(CardRows.accessibilityText(bare, locale: Self.english) == "Push the branch?")
    }
}
