import AppKit
import DesignSystem
import Kit

/// What the reader does with the cards in the conversation: a click on a hit of a card runs its
/// command, and a click on a card gives it the keys pressed while the conversation has the focus.
extension TranscriptTableController {
    /// Runs command on the card of the row rowID, giving the card the keys, and returns true; false
    /// for a command of no card, which the row runs.
    func performOnCard(_ command: String, rowID: String) -> Bool {
        guard command.hasPrefix(CardRows.commandPrefix),
            case .card(let entry) = rows.first(where: { $0.id == rowID })
        else { return false }
        model.giveKeys(to: entry)
        if Self.focusesCard(command) { document.window?.makeFirstResponder(document) }
        Task { await model.perform(card: command, on: entry) }
        return true
    }

    /// Whether a click on a hit of a card that runs command gives the conversation the focus, so the
    /// card takes the keys: a control of its element does, as a click on its body does; a button of
    /// the chrome, which answers, declines, sends an action or opens it, leaves the focus where it
    /// was, in the composer say.
    static func focusesCard(_ command: String) -> Bool {
        let chrome = [
            CardCommand.answer, CardCommand.decline, CardCommand.declineWithReason, CardCommand.open,
            CardCommand.activate,
        ]
        return !chrome.contains(command) && !command.hasPrefix(CardCommand.act(""))
    }

    /// The card the keys pressed in the conversation go to: the one the reader clicked last, as its
    /// row now stands; nil, and the keys given to none, once its row left or its question settled.
    func keyedCard() -> CardEntry? {
        guard let id = model.keyedCardID else { return nil }
        guard case .card(let entry) = infos[id]?.row, !entry.isSettled else {
            model.giveKeys(to: nil)
            return nil
        }
        return entry
    }

    /// Gives the keys to the card under a press in the conversation, or to none for a press
    /// elsewhere.
    func pressed(at point: CGPoint) {
        guard let index = document.index(at: point.y), document.frame(of: index).contains(point),
            case .card(let entry) = infos[document.ids[index]]?.row
        else {
            model.giveKeys(to: nil)
            return
        }
        model.giveKeys(to: entry)
    }
}
