import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The keys of the card the reader clicked last, which the conversation sends it while it has the
/// focus.
extension CardRowsTests {
    @Test func theCardClickedLastTakesTheDigitsAndReturnUntilTheComposerTakesTheFocus() async throws {
        var builder = ItemBuilder()
        builder.card(Self.approval)
        let (model, _) = model(builder.items)
        let seen = ElementCommands()
        model.performElement = { command, _, _, _ in seen.record(command) }
        let controller = controller(of: model)

        controller.perform(.command("card/approval/pick"), on: "itm_1")
        await eventually("the element runs its command") { seen.commands == ["card/approval/pick"] }
        #expect(controller.document.holdsCardKeys?() == true, "the conversation keeps the focus for the card")
        controller.document.keyDown(with: try Self.key("2", code: 19))
        controller.document.keyDown(with: try Self.key("\r", code: TranscriptDocument.returnKey))
        await eventually("the card takes the keys") { seen.commands.count == 3 }
        #expect(seen.commands == ["card/approval/pick", CardKey.digit(2), CardKey.return])

        _ = controller.document.resignFirstResponder()

        #expect(model.keyedCardID == nil, "the composer took the focus")
        #expect(controller.document.onCardKey?(CardKey.digit(3)) == false)
        #expect(controller.document.holdsCardKeys?() == false)
    }

    @Test func aPressOnACardGivesItTheKeysAndAPressElsewhereTakesThemBack() throws {
        var builder = ItemBuilder()
        builder.user("Push it when you are done")
        builder.card(Self.approval)
        let (model, _) = model(builder.items)
        let controller = controller(of: model)
        let card = controller.document.frame(of: try #require(controller.document.ids.firstIndex(of: "itm_2")))
        let user = controller.document.frame(of: try #require(controller.document.ids.firstIndex(of: "itm_1")))

        controller.pressed(at: CGPoint(x: card.midX, y: card.midY))
        #expect(model.keyedCardID == "itm_2")

        controller.pressed(at: CGPoint(x: user.midX, y: user.midY))
        #expect(model.keyedCardID == nil)
    }

    @Test func aCardWhoseQuestionSettlesLetsGoOfTheKeys() throws {
        var builder = ItemBuilder()
        builder.card(Self.approval)
        let (model, store) = model(builder.items)
        let seen = ElementCommands()
        model.performElement = { command, _, _, _ in seen.record(command) }
        let controller = controller(of: model)
        controller.perform(.command("card/approval/pick"), on: "itm_1")
        #expect(model.keyedCardID == "itm_1")

        var answered = builder.items[0]
        answered.card.state = .answered
        store.apply(answered)
        controller.apply()

        #expect(controller.document.onCardKey?(CardKey.digit(1)) == false)
        #expect(model.keyedCardID == nil)
        controller.perform(.command("card/approval/pick"), on: "itm_1")
        #expect(model.keyedCardID == nil, "a settled card takes no keys")
    }

    @Test func aControlOfAnElementFocusesTheConversationAButtonOfTheChromeDoesNot() {
        #expect(TranscriptTableController.focusesCard("card/approval/pick"))
        let chrome = [CardCommand.answer, CardCommand.declineWithReason, CardCommand.open, CardCommand.act("pause")]
        for command in chrome {
            #expect(!TranscriptTableController.focusesCard(command), "\(command)")
        }
    }

    @Test func aDigitOrReturnWithoutCommandGoesToTheCard() throws {
        func cardKey(_ typed: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> String? {
            TranscriptDocument.cardKey(of: try Self.key(typed, code: code, modifiers: modifiers))
        }

        #expect(try cardKey("7", 26) == CardKey.digit(7))
        #expect(try cardKey("\r", TranscriptDocument.returnKey) == CardKey.return)
        #expect(try cardKey("\u{3}", TranscriptDocument.enterKey) == CardKey.return, "the Enter of the keypad")
        #expect(try cardKey("2", 19, .command) == nil, "⌘2 is a shortcut")
        #expect(try cardKey("a", 0) == nil)
    }

    /// A key pressed in the conversation.
    static func key(_ typed: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: code))
    }
}

/// ElementCommands records the commands that reach the elements of the cards.
@MainActor
final class ElementCommands {
    private(set) var commands: [String] = []

    /// Records command, which the element runs.
    func record(_ command: String) -> Bool {
        commands.append(command)
        return true
    }
}

/// CardGate holds a command of an element until `open()`.
@MainActor
final class CardGate {
    private var waiting: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { waiting != nil }

    func wait() async {
        await withCheckedContinuation { waiting = $0 }
    }

    func open() {
        waiting?.resume()
        waiting = nil
    }
}
