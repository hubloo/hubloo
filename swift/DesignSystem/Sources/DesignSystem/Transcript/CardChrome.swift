import Foundation

/// CardHeader is the line on top of a card: its symbol, its title, a grey tag after the title, and a
/// few icon buttons at its end.
public struct CardHeader: Sendable, Hashable {
    /// The most buttons a header draws: those past them are left out.
    public static let maximumButtons = 3

    public var symbol: Symbol
    public var title: String
    /// A short grey label after the title, such as a duration or a count; nil for none.
    public var tag: String?
    /// The icon buttons at the end of the line, `maximumButtons` at most.
    public var trailing: [CardHeaderButton]

    public init(symbol: Symbol, title: String, tag: String? = nil, trailing: [CardHeaderButton] = []) {
        self.symbol = symbol
        self.title = title
        self.tag = tag
        self.trailing = trailing
    }
}

/// CardHeaderButton is an icon button of the header of a card: the command it runs, which the
/// element of the card chooses and handles, and what VoiceOver and its tooltip say of it.
public struct CardHeaderButton: Sendable, Hashable {
    public var symbol: Symbol
    public var command: String
    public var label: String

    public init(symbol: Symbol, command: String, label: String) {
        self.symbol = symbol
        self.command = command
        self.label = label
    }
}

/// CardDisplayState is where a card stands, as the chrome draws it. The times are written for the
/// reader already.
public enum CardDisplayState: Sendable, Hashable {
    /// A card that shows something and asks nothing.
    case shown
    /// A card the agent waits on for an answer.
    case waiting
    /// The user answered: summary is the answer in a few words.
    case answered(summary: String, time: String)
    /// The user declined, with the reason they gave, if any.
    case declined(comment: String?, time: String)
    /// The agent stopped waiting, as its run ended.
    case cancelled(time: String)
    /// The question was dropped as the session restarted or was forked.
    case lost(time: String)

    /// Whether the card asks no more: it then folds into one line the reader opens.
    public var isSettled: Bool {
        switch self {
        case .shown, .waiting: false
        case .answered, .declined, .cancelled, .lost: true
        }
    }
}

/// CardFooter is the line of buttons under a card: the decline button on the left of the buttons of
/// its kind, so every asking card declines the same way.
public struct CardFooter: Sendable, Hashable {
    /// The button that declines the question, nil for a card without one.
    public var decline: CardDecline?
    public var buttons: [CardFooterButton]

    public init(decline: CardDecline?, buttons: [CardFooterButton]) {
        self.decline = decline
        self.buttons = buttons
    }
}

/// CardDecline is the button that declines the question of an asking card. The chrome owns it: it
/// draws it grey on the left of the buttons of the kind and gives it its command, so every card
/// declines the same way. The kind gives its label alone, and whether a click asks the user for a
/// reason first, in a sheet of the chat, or declines at once.
public struct CardDecline: Sendable, Hashable {
    public var label: String
    /// Whether a click asks the user why before declining: the label then ends with an ellipsis.
    public var asksReason: Bool

    public init(label: String, asksReason: Bool) {
        self.label = label
        self.asksReason = asksReason
    }

    /// The command the button runs.
    public var command: String {
        asksReason ? CardCommand.declineWithReason : CardCommand.decline
    }

    /// "Refuse…", which asks for a reason first: the decline of a card that asks for leave.
    public static func refuse(locale: Locale = .current) -> CardDecline {
        CardDecline(label: LocalizedStringResource("Refuse…", bundle: #bundle).string(in: locale), asksReason: true)
    }

    /// "Cancel", which declines at once: the decline of a card the user fills in.
    public static func cancel(locale: Locale = .current) -> CardDecline {
        CardDecline(label: LocalizedStringResource("Cancel", bundle: #bundle).string(in: locale), asksReason: false)
    }
}

/// CardFooterButton is a button of the footer of a card: its label, the command it runs and its
/// emphasis.
public struct CardFooterButton: Sendable, Hashable {
    public var title: String
    public var command: String
    public var style: CardButtonStyle

    public init(title: String, command: String, style: CardButtonStyle) {
        self.title = title
        self.command = command
        self.style = style
    }
}

/// CardButtonStyle is the emphasis of a button of a card, as a sheet of confirmation draws its own.
public enum CardButtonStyle: Sendable, Hashable, CaseIterable {
    /// The filled accent button of the answer the card proposes.
    case primary
    /// A grey button, for the other choices and the decline.
    case secondary
    /// The filled red button of an answer that cannot be undone, named after its action.
    case danger
}

/// CardCommand names the commands of the chrome of a card, which the chat runs for the card of the
/// row. The element of a card names its own commands, which the chat hands to the element.
public enum CardCommand {
    /// Sends the answer the card holds.
    public static let answer = "card/answer"
    /// Declines the question of the card.
    public static let decline = "card/decline"
    /// Asks the user why they decline the question of the card, then declines it.
    public static let declineWithReason = "card/decline/reason"
    /// Opens or folds back a card whose question is settled.
    public static let open = "card/open"
    /// Hosts the body of a card in place of its poster.
    public static let activate = "card/activate"

    /// The command of an action of a card, which sends the agent a message.
    public static func act(_ actionID: String) -> String { "card/act/\(actionID)" }

    /// The key of the slot the hosted body of the card of an entry stands in.
    public static func slot(_ entryID: String) -> String { "card:\(entryID)" }
}

extension AccessibilityText {
    /// card says a card as its line shows it: its title, then whether it waits for the user or how
    /// its question was settled, with the answer or the reason and the time: "Push the branch?,
    /// answered, Approved, 14:32".
    public static func card(title: String, state: CardDisplayState, locale: Locale = .current) -> String {
        switch state {
        case .shown:
            title
        case .waiting:
            sentence([title, LocalizedStringResource("waiting for your answer", bundle: #bundle).string(in: locale)])
        case .answered(let summary, let time):
            sentence([title, LocalizedStringResource("answered", bundle: #bundle).string(in: locale), summary, time])
        case .declined(let comment, let time):
            sentence([title, LocalizedStringResource("declined", bundle: #bundle).string(in: locale), comment, time])
        case .cancelled(let time):
            sentence([title, LocalizedStringResource("cancelled", bundle: #bundle).string(in: locale), time])
        case .lost(let time):
            sentence([title, LocalizedStringResource("lost", bundle: #bundle).string(in: locale), time])
        }
    }
}
