import Composer
import DesignSystem
import Foundation
import Kit
import Observation
import Synchronization

/// ElementCommand runs a command of the element of a card, which changes the state of the card it is
/// handed and returns whether it did: `CardRows.perform`.
typealias ElementCommand =
    @MainActor (_ command: String, _ entry: CardEntry, _ state: inout CardRowState, _ context: CardContext) async
    -> Bool

/// PendingCardConfirmation is a question a card asks the user before it goes on, which the chat
/// shows in its sheet: the confirm of a button that sends the agent a message, or one its element
/// asks (`CardContext.confirm`).
public struct PendingCardConfirmation: Equatable, Sendable {
    let id: Int
    public let confirmation: Confirmation
    let reply: CardConfirmationReply

    public static func == (lhs: PendingCardConfirmation, rhs: PendingCardConfirmation) -> Bool {
        lhs.id == rhs.id
    }
}

/// CardConfirmationReply gives the answer of the user to whoever asked a question of a card, once:
/// the sheet, the chat as it closes, or the next question, whichever answers first.
final class CardConfirmationReply: Sendable {
    private let waiting: Mutex<CheckedContinuation<Bool, Never>?>

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        waiting = Mutex(continuation)
    }

    func answer(_ confirmed: Bool) {
        let continuation = waiting.withLock { waiting in
            let continuation = waiting
            waiting = nil
            return continuation
        }
        continuation?.resume(returning: confirmed)
    }
}

/// PendingCardDecline is the card whose question the user declines, while the chat asks them why.
public struct PendingCardDecline: Equatable, Sendable {
    public let entry: CardEntry

    /// The title of the card, which the question quotes.
    public var title: String { entry.card.title }
}

/// Where the fetch of an asset of a card stands.
enum AssetFetch: Equatable {
    case fetching
    case ready
    case failed
}

/// What the reader does with the cards the agent shows: the commands of their chrome (answering,
/// declining, a button that sends the agent a message, opening a settled card, activating a body
/// SwiftUI draws) and those of their elements, the keys of the card clicked last, and what each card
/// works with, its context. The model holds the state of each card by the id of its entry, as it
/// holds the details of the tool rows, so a card rebuilt or shown again stays as the reader left it.
extension ChatModel {
    /// The state of the card of an entry, as the reader left it.
    public func cardState(_ entryID: String) -> CardRowState {
        cardStates[entryID] ?? CardRowState()
    }

    /// The context of the card of an entry at the reading size of the conversation: its machine and
    /// session, the folder its agent works in and whether its machine is this Mac, the assets fetched
    /// so far, and its senders. It starts fetching the assets the card lists that the chat has not
    /// asked for yet, each once: the row is laid out again as each arrives.
    public func cardContext(for entry: CardEntry, readingSize: ReadingSize = .medium) -> CardContext {
        fetchAssets(of: entry)
        let machineID = store.machine(of: entry.sessionID) ?? ""
        let ids = entry.card.assets.map(\.assetID)
        let assets = CardAssets(
            ready: Set(ids.filter { assetFetches[$0] == .ready }),
            failed: Set(ids.filter { assetFetches[$0] == .failed }),
            undecodable: Set(ids.filter(assetBytes.isUndecodable)), machineID: machineID,
            sessionID: entry.sessionID, decodes: ids.reduce(0) { $0 + assetDecodes[$1, default: 0] },
            bytes: assetBytes)
        return CardContext(
            machineID: machineID, sessionID: entry.sessionID,
            folder: store.session(entry.sessionID).map(Self.workingFolder(of:)) ?? "",
            isLocal: !machineID.isEmpty && store.reachesLocally(machineID), assets: assets, readingSize: readingSize,
            answer: { [weak self] answer in await self?.answerCard(entry, with: answer) },
            decline: { [weak self] comment in await self?.declineCard(entry, comment: comment) },
            perform: { [weak self] command in await self?.perform(card: command, on: entry) },
            file: { [weak self] assetID in await self?.assetFile(assetID, of: entry) },
            quickLook: { [weak self] assetIDs, selected in
                await self?.quickLook(assetIDs, selected: selected, of: entry)
            },
            confirm: { [weak self] confirmation in await self?.ask(confirmation) ?? false })
    }

    /// The folder the agent of a session works in, as the service resolves the paths of its cards:
    /// its worksite while the session holds one it has not let go, else the folder the user chose.
    static func workingFolder(of session: Hubloo_V1_Session) -> String {
        let worksite = session.worksite
        return session.hasWorksite && !worksite.dir.isEmpty && !worksite.released ? worksite.dir : session.cwd
    }

    /// Runs a command of the card of entry: those of the chrome here, any other by the element of
    /// the card. A command that changes what the reader sees has the conversation lay the card out
    /// again; what an element changes after an await lands on what the reader did meanwhile.
    public func perform(card command: String, on entry: CardEntry) async {
        var state = cardState(entry.id)
        let context = cardContext(for: entry)
        switch command {
        case CardCommand.answer:
            guard let answer = CardRows.answer(for: entry, state: state, context: context) else { return }
            await context.answer(answer)
        case CardCommand.decline:
            await context.decline()
        case CardCommand.declineWithReason:
            pendingDecline = PendingCardDecline(entry: entry)
        case CardCommand.open:
            state.isOpen.toggle()
            setCardState(state, of: entry.id)
        case CardCommand.activate:
            state.isActive = true
            setCardState(state, of: entry.id)
        case _ where command.hasPrefix(Self.actPrefix):
            await act(String(command.dropFirst(Self.actPrefix.count)), on: entry)
        default:
            let before = state
            guard await performElement(command, entry, &state, context) else { return }
            var current = cardState(entry.id)
            current.take(state, from: before)
            setCardState(current, of: entry.id)
        }
    }

    /// Answers the question of a card the sheet asks, and closes the sheet.
    public func answer(_ question: PendingCardConfirmation, confirmed: Bool) {
        question.reply.answer(confirmed)
        if pendingCardConfirmation == question { pendingCardConfirmation = nil }
    }

    /// Closes the sheet of the question of a card, which answers no unless its action answered yes
    /// first: the sheet lets go of its question before it runs its action.
    public func closeConfirmation(_ question: PendingCardConfirmation) {
        if pendingCardConfirmation == question { pendingCardConfirmation = nil }
        Task { question.reply.answer(false) }
    }

    /// Declines the question of the card the user declines, with the reason they gave, empty for
    /// none.
    public func confirmDecline(_ decline: PendingCardDecline, comment: String) async {
        pendingDecline = nil
        await declineCard(decline.entry, comment: comment.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Lets go of the card the user no longer declines.
    public func cancelDecline() {
        pendingDecline = nil
    }

    /// The line a message waiting in the queue draws for the button of a card it was sent by, named
    /// by the cards among the rows; nil for a message the user typed, which shows its text.
    public func queuedLine(of message: QueuedMessage) -> String? {
        guard let ref = message.cardAction else { return nil }
        return CardActionLine(ref, in: rowsBuilder.cards[ref.cardID]).line ?? CardActionLine.unknownLine
    }

    // MARK: - The keys of the card clicked last

    /// Gives the card of entry the keys pressed in the conversation, as the reader clicks it; nil, or
    /// a card whose question is settled, gives them to none.
    func giveKeys(to entry: CardEntry?) {
        keyedCardID = entry.flatMap { $0.isSettled ? nil : $0.id }
    }

    /// Sends key (`CardKey`) to the card of entry, as it now stands, when it holds the keys: false,
    /// and the keys given to none, once it left the conversation or its question settled.
    func send(key: String, to entry: CardEntry?) -> Bool {
        guard let entry, entry.id == keyedCardID, !entry.isSettled else {
            keyedCardID = nil
            return false
        }
        Task { await perform(card: key, on: entry) }
        return true
    }

    // MARK: - Lifetime

    /// Lets go of what the chat holds outside its window as it closes: the files it wrote in clear
    /// for the assets of its cards, a question of a card still open, and the fetches waiting for a
    /// machine to come back.
    public func close() {
        if let question = pendingCardConfirmation { answer(question, confirmed: false) }
        for retry in assetRetries.values { retry.cancel() }
        assetRetries = [:]
        keyedCardID = nil
        store.eraseAssetFiles(of: sessionID)
    }

    // MARK: - Sending

    /// The commands of the buttons of a card start with it, followed by the id of the button.
    private static let actPrefix = CardCommand.act("")

    /// Runs the button actionID of the card of entry: sends its message, once the user confirmed it
    /// when the card asks to.
    private func act(_ actionID: String, on entry: CardEntry) async {
        guard let action = entry.card.actions.first(where: { $0.actionID == actionID }) else { return }
        if !action.confirm.isEmpty {
            let confirmation = Confirmation(
                action.confirm, action: action.label, isDestructive: action.style == .destructive)
            guard await ask(confirmation) else { return }
        }
        await sending(entry, refusal: Self.actionRefused) {
            try await self.commands.actOnCard(sessionID: entry.sessionID, cardID: entry.card.cardID, actionID: actionID)
        }
    }

    /// Asks confirmation in the sheet of the chat, and returns whether the user confirmed: one
    /// question at a time, a new one answering no to the one still open.
    func ask(_ confirmation: Confirmation) async -> Bool {
        if let open = pendingCardConfirmation { answer(open, confirmed: false) }
        return await withCheckedContinuation { continuation in
            cardQuestions += 1
            pendingCardConfirmation = PendingCardConfirmation(
                id: cardQuestions, confirmation: confirmation, reply: CardConfirmationReply(continuation))
        }
    }

    private func answerCard(_ entry: CardEntry, with answer: Hubloo_V1_CardAnswer) async {
        await sending(entry, refusal: Self.answerRefused) {
            try await self.commands.answerCard(sessionID: entry.sessionID, cardID: entry.card.cardID, answer: answer)
        }
    }

    private func declineCard(_ entry: CardEntry, comment: String) async {
        await sending(entry, refusal: Self.answerRefused) {
            try await self.commands.declineCard(sessionID: entry.sessionID, cardID: entry.card.cardID, comment: comment)
        }
    }

    /// Sends what the user did with the card of entry, one command of a card at a time: a second
    /// click while one goes does nothing, and the card shows the command on its way, its buttons
    /// grey, until it ends. A refusal shows the failure refusal, but for a card that no longer waits,
    /// answered meanwhile, which the card shows itself.
    private func sending(_ entry: CardEntry, refusal: String, _ command: @escaping @MainActor () async throws -> Void)
        async
    {
        let cardID = entry.card.cardID
        guard !cardsSending.contains(cardID) else { return }
        cardsSending.insert(cardID)
        didToggleDetail?(entry.id)
        defer {
            cardsSending.remove(cardID)
            didToggleDetail?(entry.id)
        }
        await run(refusal: refusal) {
            do {
                try await command()
            } catch let error as APIError where error.code == Self.cardNotWaiting {
                self.logger.info("answer a card that no longer waits")
            }
        }
    }

    /// The code the service refuses an answer with once the card no longer waits.
    static let cardNotWaiting = "CARD_NOT_WAITING"

    // MARK: - Assets

    /// A file holding the asset assetID of the card of entry in clear, written through the store;
    /// nil for an asset the card does not list, or one the store cannot write.
    func assetFile(_ assetID: String, of entry: CardEntry) async -> URL? {
        guard let asset = entry.card.assets.first(where: { $0.assetID == assetID }) else { return nil }
        do {
            return try await fetchAssetFile(entry.sessionID, asset)
        } catch {
            logger.error("write the file of an asset of a card: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Shows the assets assetIDs of the card of entry in Quick Look, the one at selected first, each
    /// as its file in clear: those that cannot be written are left out, and the one before the
    /// selected shows first when the selected is.
    func quickLook(_ assetIDs: [String], selected: Int, of entry: CardEntry) async {
        var files: [URL] = []
        var first = 0
        for (index, assetID) in assetIDs.enumerated() {
            guard let file = await assetFile(assetID, of: entry) else { continue }
            if index <= selected { first = files.count }
            files.append(file)
        }
        guard !files.isEmpty else { return }
        showQuickLook?(files, first)
    }

    /// Fetches, once each, the assets the card of entry lists, decodes the images the layouts asked
    /// for off the main thread, as the media type the card declares, and has the cards that show
    /// each lay out again as it arrives. A fetch that fails is tried again once the machine comes
    /// back after a break.
    private func fetchAssets(of entry: CardEntry) {
        let machineID = store.machine(of: entry.sessionID) ?? ""
        for asset in entry.card.assets where !asset.assetID.isEmpty {
            let assetID = asset.assetID
            assetEntries[assetID, default: []].insert(entry.id)
            guard assetFetches[assetID] == nil else { continue }
            assetFetches[assetID] = .fetching
            assetBytes.declare(asset.mediaType, for: assetID)
            let fetch = fetchAsset
            let bytes = assetBytes
            let key = CardAssets.imageKey(machineID: machineID, sessionID: entry.sessionID, assetID: assetID)
            Task { [weak self] in
                do {
                    let data = try await fetch(entry.sessionID, assetID)
                    await bytes.predecode(assetID, key: key, data: data)
                    self?.assetArrived(assetID, data: data)
                } catch {
                    self?.logger.error("fetch an asset of a card: \(error.localizedDescription, privacy: .public)")
                    self?.assetArrived(assetID, data: nil)
                    self?.fetchAgainOnReturn(assetID, sessionID: entry.sessionID)
                }
            }
        }
    }

    private func assetArrived(_ assetID: String, data: Data?) {
        if let data {
            assetBytes.keep(data, for: assetID)
            assetFetches[assetID] = .ready
        } else {
            assetFetches[assetID] = .failed
        }
        layOutCards(showing: assetID)
    }

    /// Has the cards that show an asset lay out again once an image of it a layout on the main
    /// thread missed is decoded, or once its bytes turn out to decode to no image.
    func assetDecoded(_ assetID: String) {
        assetDecodes[assetID, default: 0] += 1
        layOutCards(showing: assetID)
    }

    /// Forgets the failed fetch of an asset once the machine of its session is live again after a
    /// break, and has the cards that show it fetch it again: a machine out of reach as the card
    /// first showed brings its assets once it is back.
    private func fetchAgainOnReturn(_ assetID: String, sessionID: String) {
        guard let machineID = store.machine(of: sessionID) else { return }
        let store = store
        // A machine already away as the fetch failed comes back as soon as it is live.
        let awayAlready = store.connectionState(of: machineID) != .live
        assetRetries[assetID]?.cancel()
        assetRetries[assetID] = Task { [weak self] in
            var wasAway = awayAlready
            for await state in Observations({ store.connectionState(of: machineID) }) {
                if state != .live {
                    wasAway = true
                } else if wasAway {
                    break
                }
            }
            guard !Task.isCancelled, let self else { return }
            assetRetries[assetID] = nil
            guard assetFetches[assetID] == .failed else { return }
            assetFetches[assetID] = nil
            layOutCards(showing: assetID)
        }
    }

    private func layOutCards(showing assetID: String) {
        for entryID in assetEntries[assetID] ?? [] { didToggleDetail?(entryID) }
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
