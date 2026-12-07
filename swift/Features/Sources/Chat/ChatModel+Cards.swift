import Composer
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

/// PendingCardDecline is the card whose question the user declines, while the chat asks them why.
public struct PendingCardDecline: Equatable, Sendable {
    public let entry: CardEntry

    /// The title of the card, which the question names.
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
/// SwiftUI draws) and those of their elements, and what each card works with, its context. The
/// model holds the state of each card by the id of its entry, as it holds the details of the tool
/// rows, so a card rebuilt or shown again stays as the reader left it.
extension ChatModel {
    /// The state of the card of an entry, as the reader left it.
    public func cardState(_ entryID: String) -> CardRowState {
        cardStates[entryID] ?? CardRowState()
    }

    /// The context of the card of an entry: its machine and session, the folder its agent works in
    /// and whether its machine is this Mac, the assets fetched so far, and the senders of its answer.
    /// It starts fetching the assets the card lists that the chat has not asked for yet, each once:
    /// the row is laid out again as each arrives.
    public func cardContext(for entry: CardEntry) -> CardContext {
        fetchAssets(of: entry)
        let machineID = store.machine(of: entry.sessionID) ?? ""
        let ids = entry.card.assets.map(\.assetID)
        let assets = CardAssets(
            ready: Set(ids.filter { assetFetches[$0] == .ready }),
            failed: Set(ids.filter { assetFetches[$0] == .failed }), machineID: machineID,
            sessionID: entry.sessionID, bytes: assetBytes)
        return CardContext(
            machineID: machineID, sessionID: entry.sessionID,
            folder: store.session(entry.sessionID).map(Self.workingFolder(of:)) ?? "",
            isLocal: !machineID.isEmpty && store.reachesLocally(machineID), assets: assets,
            answer: { [weak self] answer in await self?.answerCard(entry, with: answer) },
            decline: { [weak self] comment in await self?.declineCard(entry, comment: comment) })
    }

    /// The folder the agent of a session works in, as the service resolves the paths of its cards:
    /// its worksite while the session holds one it has not let go, else the folder the user chose.
    static func workingFolder(of session: Hubloo_V1_Session) -> String {
        let worksite = session.worksite
        return session.hasWorksite && !worksite.dir.isEmpty && !worksite.released ? worksite.dir : session.cwd
    }

    /// Runs a command of the card of entry: those of the chrome here, any other by the element of
    /// the card. A command that changes what the reader sees has the conversation lay the card out
    /// again.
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
            guard await CardRows.perform(command, entry: entry, state: &state, context: context) else { return }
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
        await sending(action.cardID, refusal: Self.actionRefused) {
            try await self.commands.actOnCard(
                sessionID: action.sessionID, cardID: action.cardID, actionID: action.actionID)
        }
    }

    private func answerCard(_ entry: CardEntry, with answer: Hubloo_V1_CardAnswer) async {
        await sending(entry.card.cardID, refusal: Self.answerRefused) {
            try await self.commands.answerCard(sessionID: entry.sessionID, cardID: entry.card.cardID, answer: answer)
        }
    }

    private func declineCard(_ entry: CardEntry, comment: String) async {
        await sending(entry.card.cardID, refusal: Self.answerRefused) {
            try await self.commands.declineCard(sessionID: entry.sessionID, cardID: entry.card.cardID, comment: comment)
        }
    }

    /// Sends what the user did with the card cardID, one command of a card at a time: a second click
    /// while one goes does nothing. A refusal shows the failure refusal, but for a card that no
    /// longer waits, answered meanwhile, which the card shows itself.
    private func sending(_ cardID: String, refusal: String, _ command: @escaping @MainActor () async throws -> Void)
        async
    {
        guard !cardsSending.contains(cardID) else { return }
        cardsSending.insert(cardID)
        defer { cardsSending.remove(cardID) }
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

    /// Fetches, once each, the assets the card of entry lists, and has the cards that show each lay
    /// out again as it arrives.
    private func fetchAssets(of entry: CardEntry) {
        for asset in entry.card.assets where !asset.assetID.isEmpty {
            let assetID = asset.assetID
            assetEntries[assetID, default: []].insert(entry.id)
            guard assetFetches[assetID] == nil else { continue }
            assetFetches[assetID] = .fetching
            let fetch = fetchAsset
            Task { [weak self] in
                do {
                    let data = try await fetch(entry.sessionID, assetID)
                    self?.assetArrived(assetID, data: data)
                } catch {
                    self?.logger.error("fetch an asset of a card: \(error.localizedDescription, privacy: .public)")
                    self?.assetArrived(assetID, data: nil)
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
