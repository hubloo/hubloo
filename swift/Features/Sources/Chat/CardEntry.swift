import Foundation
import Kit

/// CardEntry is a card the agent showed, as its row of the conversation holds it: the id of its
/// item, which names the row, the session it belongs to, which its commands go to, and the card.
public struct CardEntry: Equatable, Sendable {
    public let id: String
    public let sessionID: String
    public let card: Hubloo_V1_Card

    public init(id: String, sessionID: String, card: Hubloo_V1_Card) {
        self.id = id
        self.sessionID = sessionID
        self.card = card
    }
}

/// CardRowState is what the reader did with a card, which its row is laid out in: the chat model
/// holds it by the id of the entry, so a card changed by the agent, laid out again or shown again
/// stays as the reader left it.
public struct CardRowState: Hashable, Sendable {
    /// Whether a card whose question is settled shows whole rather than as its line.
    public var isOpen = false
    /// Whether the body SwiftUI draws stands in place of its poster.
    public var isActive = false
    /// What the element of the card keeps, as it chooses: a column sorted by, a step, a slide.
    public var element: [String: String] = [:]
    /// Whether an answer, a decline or an action of the card is on its way: the chrome greys its
    /// buttons and turns a spinner beside them. The chat sets it as it lays the row out; a command
    /// of an element never changes it.
    public var isSending = false

    public init(isOpen: Bool = false, isActive: Bool = false, element: [String: String] = [:]) {
        self.isOpen = isOpen
        self.isActive = isActive
        self.element = element
    }

    /// Takes what changed from before to after, field by field and key by key of element, onto the
    /// state as the reader left it meanwhile: a command of an element that awaited keeps what the
    /// commands that ran during its wait changed.
    mutating func take(_ after: CardRowState, from before: CardRowState) {
        if after.isOpen != before.isOpen { isOpen = after.isOpen }
        if after.isActive != before.isActive { isActive = after.isActive }
        let keys = Set(before.element.keys).union(after.element.keys)
        for key in keys where after.element[key] != before.element[key] {
            element[key] = after.element[key]
        }
    }
}

extension CardEntry {
    /// Whether the question of the card is settled: answered, declined, cancelled or lost. A card
    /// that shows something never settles.
    var isSettled: Bool {
        switch card.state {
        case .answered, .declined, .cancelled, .lost: true
        case .waiting, .shown, .unspecified, .UNRECOGNIZED: false
        }
    }
}

/// CardActionLine is the button of a card a message of the user stands for: the message the user
/// sent by clicking it, which draws as one grey line naming the button and the card rather than as
/// a bubble.
public struct CardActionLine: Equatable, Sendable {
    public let cardID: String
    public let actionID: String
    /// The title of the card, nil while the card is not among the rows, as in a page not loaded.
    public let cardTitle: String?
    /// The label of the button, nil while the card is not among the rows or no longer has it.
    public let label: String?

    public init(cardID: String, actionID: String, cardTitle: String? = nil, label: String? = nil) {
        self.cardID = cardID
        self.actionID = actionID
        self.cardTitle = cardTitle
        self.label = label
    }

    /// The button named in its card, when the card is known: nil leaves the line to be named once
    /// the card comes among the rows.
    init(_ ref: Hubloo_V1_CardActionRef, in card: Hubloo_V1_Card?) {
        self.init(
            cardID: ref.cardID, actionID: ref.actionID, cardTitle: card?.title,
            label: card?.actions.first { $0.actionID == ref.actionID }?.label)
    }

    /// Whether the card of the button is known.
    var isNamed: Bool { cardTitle != nil }

    /// The line, in the language of the app: "Pause · PostgreSQL migration", or "A button of
    /// “PostgreSQL migration”" for a button the card no longer has, as a card the agent showed again
    /// under its key; nil while the card is not known.
    var line: String? {
        guard let cardTitle else { return nil }
        guard let label else { return String(localized: "A button of “\(cardTitle)”", bundle: #bundle) }
        return String(localized: "\(label) · \(cardTitle)", bundle: #bundle)
    }

    /// The line of a button whose card the chat does not hold, for a message that shows no text.
    static var unknownLine: String {
        String(localized: "A button of a card", bundle: #bundle)
    }
}
