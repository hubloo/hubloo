import DesignSystem
import Foundation
import Kit

/// PendingCardAction is the button of a card whose message waits for the user to confirm it, with
/// the question the card asks first.
public struct PendingCardAction: Equatable, Sendable {
    public let sessionID: String
    public let cardID: String
    public let actionID: String
    public let confirmation: Confirmation
}

/// What the reader does with the cards the agent shows: the commands of their chrome (answering,
/// declining, a button that sends the agent a message, opening a settled card, activating a body
/// SwiftUI draws) and those of their elements. The model holds the state of each card by the id of
/// its entry, as it holds the details of the tool rows, so a card rebuilt or shown again stays as
/// the reader left it.
extension ChatModel {
    /// The state of the card of an entry, as the reader left it.
    public func cardState(_ entryID: String) -> CardRowState {
        cardStates[entryID] ?? CardRowState()
    }

    /// Runs a command of the card of entry: those of the chrome here, any other by the element of
    /// the card. A command that changes what the reader sees has the conversation lay the card out
    /// again.
    public func perform(card command: String, on entry: CardEntry) async {
        let card = entry.card
        var state = cardState(entry.id)
        switch command {
        case CardCommand.answer:
            guard let answer = CardRows.answer(for: entry) else { return }
            await run(refusal: Self.answerRefused) {
                try await self.commands.answerCard(sessionID: entry.sessionID, cardID: card.cardID, answer: answer)
            }
        case CardCommand.decline:
            await run(refusal: Self.answerRefused) {
                try await self.commands.declineCard(sessionID: entry.sessionID, cardID: card.cardID, comment: "")
            }
        case CardCommand.open:
            state.isOpen.toggle()
            setCardState(state, of: entry.id)
        case CardCommand.activate:
            state.isActive = true
            setCardState(state, of: entry.id)
        case _ where command.hasPrefix(Self.actPrefix):
            await act(String(command.dropFirst(Self.actPrefix.count)), on: entry)
        default:
            guard CardRows.perform(command, entry: entry, state: &state, commands: commands) else { return }
            setCardState(state, of: entry.id)
        }
    }

    /// Sends the message of the button of a card the user confirmed.
    public func confirmCardAction(_ action: PendingCardAction) async {
        pendingCardAction = nil
        await send(action)
    }

    /// Lets go of the button of a card whose message the user did not confirm.
    public func cancelCardAction() {
        pendingCardAction = nil
    }

    /// The commands of the buttons of a card start with it, followed by the id of the button.
    private static let actPrefix = CardCommand.act("")

    /// Runs the button actionID of the card of entry: sends its message, once the user confirmed it
    /// when the card asks to.
    private func act(_ actionID: String, on entry: CardEntry) async {
        guard let action = entry.card.actions.first(where: { $0.actionID == actionID }) else { return }
        let confirmation = Confirmation(
            action.confirm, action: action.label, isDestructive: action.style == .destructive)
        let pending = PendingCardAction(
            sessionID: entry.sessionID, cardID: entry.card.cardID, actionID: actionID, confirmation: confirmation)
        if action.confirm.isEmpty {
            await send(pending)
        } else {
            pendingCardAction = pending
        }
    }

    private func send(_ action: PendingCardAction) async {
        await run(refusal: Self.actionRefused) {
            try await self.commands.actOnCard(
                sessionID: action.sessionID, cardID: action.cardID, actionID: action.actionID)
        }
    }

    /// Keeps the state of a card and has the conversation lay it out again, when it changed.
    private func setCardState(_ state: CardRowState, of entryID: String) {
        guard state != cardState(entryID) else { return }
        cardStates[entryID] = state
        didToggleDetail?(entryID)
    }

    static var answerRefused: String {
        String(localized: "Couldn’t send your answer to the agent.", bundle: #bundle)
    }
    static var actionRefused: String {
        String(localized: "Couldn’t send this action to the agent.", bundle: #bundle)
    }
}
