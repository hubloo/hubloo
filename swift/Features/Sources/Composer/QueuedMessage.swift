import Kit

/// QueuedMessage is a message of the user waiting in the queue of the agent: sent while the agent
/// works, it reaches the agent at once and waits there until the agent takes it, in between two
/// steps of its turn or once the turn ends. Until then it can be sent now, edited or removed, unless
/// another agent or the service sent it.
public struct QueuedMessage: Sendable, Equatable, Identifiable {
    /// The id of its item.
    public let id: String
    /// The identifier the app gave the message, which the service takes it back by.
    public let clientMessageID: String
    public let text: String
    /// The position of its item among the items of the session.
    public let position: Int64
    /// The previews of the images it carries, in their order.
    public let images: [Hubloo_V1_ImagePreview]
    /// The button of a card the user sent the message by clicking, nil for a message they typed:
    /// its text is then the sentence the agent reads, which the chat never shows.
    public let cardAction: Hubloo_V1_CardActionRef?
    /// Who sent the message in place of the user; nil for a message of the user.
    public let sender: Hubloo_V1_MessageSender?

    public init(
        id: String, clientMessageID: String, text: String, position: Int64 = 0,
        images: [Hubloo_V1_ImagePreview] = [], cardAction: Hubloo_V1_CardActionRef? = nil,
        sender: Hubloo_V1_MessageSender? = nil
    ) {
        self.id = id
        self.clientMessageID = clientMessageID
        self.text = text
        self.position = position
        self.images = images
        self.cardAction = cardAction
        self.sender = sender
    }

    /// The message an item waiting in the queue holds.
    init(_ item: Hubloo_V1_Item) {
        let message = item.userMessage
        self.init(
            id: item.id, clientMessageID: message.clientMessageID, text: message.text, position: item.position,
            images: message.images, cardAction: message.hasCardAction ? message.cardAction : nil,
            sender: message.hasSender ? message.sender : nil)
    }

    /// Two messages are the same when they hold the same text, the same number of images and the
    /// same button of a card: the previews of an item never change, and comparing them would read
    /// their bytes.
    public static func == (lhs: QueuedMessage, rhs: QueuedMessage) -> Bool {
        lhs.id == rhs.id && lhs.clientMessageID == rhs.clientMessageID && lhs.text == rhs.text
            && lhs.position == rhs.position && lhs.images.count == rhs.images.count
            && lhs.cardAction == rhs.cardAction && lhs.sender == rhs.sender
    }

    /// The messages waiting in the queue among items, in the order they were sent, but for those no app
    /// shows.
    public static func waiting(in items: some Sequence<Hubloo_V1_Item>) -> [QueuedMessage] {
        items.filter { isWaiting($0) && !$0.userMessage.hidden }.map(QueuedMessage.init)
    }

    /// Whether an item is a message of the user waiting in the queue of the agent of the session.
    public static func isWaiting(_ item: Hubloo_V1_Item) -> Bool {
        guard item.agentID.isEmpty, case .userMessage(let message) = item.content else { return false }
        return message.queued
    }
}

/// QueueReader keeps the messages waiting in the queue among the items of a session, reading again
/// only the items that changed since it last read them: a session of tens of thousands of items is
/// read whole only when its list was set whole.
@MainActor
final class QueueReader {
    private var scope: ItemScope?
    private var revision: Int?
    private var waiting: [QueuedMessage] = []

    /// The messages waiting among the items of a list in scope, at revision of the list, given how
    /// the list changed since a revision; items whose list has no revision are read whole, as those
    /// of a list read after another.
    func messages(
        in items: [Hubloo_V1_Item], scope: ItemScope, revision: Int?, change: (Int) -> ItemsChange?
    ) -> [QueuedMessage] {
        if scope == self.scope, let revision, revision == self.revision { return waiting }
        let old = scope == self.scope ? self.revision : nil
        self.scope = scope
        self.revision = revision
        guard revision != nil, let old, let change = change(old) else { return readWhole(items) }
        // Older items came before the others, and the items from changedFrom on came or changed;
        // those in between are the ones read before.
        let prepended = min(change.prepended, items.count)
        var kept = waiting
        if let from = change.changedFrom, from < items.count {
            guard from >= prepended else { return readWhole(items) }
            kept.removeAll { $0.position >= items[from].position }
            kept += QueuedMessage.waiting(in: items[from...])
        }
        waiting = QueuedMessage.waiting(in: items[..<prepended]) + kept
        return waiting
    }

    private func readWhole(_ items: [Hubloo_V1_Item]) -> [QueuedMessage] {
        waiting = QueuedMessage.waiting(in: items)
        return waiting
    }
}
