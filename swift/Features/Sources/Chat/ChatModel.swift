import Composer
import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation
import os

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

/// RewindState is where the rewind started by a double Escape stands: the messages of the user to
/// choose from, the chosen one, and whether the dock now asks what to restore.
public struct RewindState: Equatable, Sendable {
    public let candidates: [UserRow]
    public private(set) var selectedIndex: Int
    public var isConfirming = false

    public var selected: UserRow { candidates[selectedIndex] }

    init?(candidates: [UserRow]) {
        guard !candidates.isEmpty else { return nil }
        self.candidates = candidates
        selectedIndex = candidates.count - 1
    }

    mutating func move(by offset: Int) {
        selectedIndex = min(max(selectedIndex + offset, 0), candidates.count - 1)
    }
}

/// ChatModel drives the chat of a session: its rows, the paging of older items, the title, the
/// actions on the messages of the user, the chat of a sub-agent and the rewind. It reads the Store
/// and sends commands; it never writes the state of the session.
@MainActor @Observable
public final class ChatModel {
    public let sessionID: String
    /// The composer under the chat.
    public let composer: ComposerModel
    /// The Markdown and diffs already rendered.
    public let renderCache = RenderCache()
    /// The sub-agent whose chat is open, nil for the chat of the session.
    public internal(set) var openedAgent: AgentEntry?
    /// The sub-agent whose first page of items came, or failed to: its chat shows its prompt from
    /// then on, once whether older items remain is known.
    var loadedAgent: String?
    /// What messages call the sub-agents of the session, for the chat of one of them.
    @ObservationIgnored let agentDirectory = AgentDirectory()
    /// The rewind in progress.
    public private(set) var rewind: RewindState?
    /// failure says, in the words of the user, why the last action on a message was refused; nil
    /// once the user dismissed it.
    public private(set) var failure: String?
    /// Whether the last load of the conversation failed: the chat offers to try again.
    public private(set) var loadFailed = false
    /// What opens a session forked from a message.
    @ObservationIgnored public var onFork: (@MainActor (String) -> Void)?
    /// What the conversation does once a detail opened or closed: it lays out the row of the entry,
    /// which stays under the pointer.
    @ObservationIgnored var didToggleDetail: (@MainActor (String) -> Void)?

    @ObservationIgnored let store: Store
    @ObservationIgnored let commands: any SessionCommands
    @ObservationIgnored let history: any HistoryCommands
    @ObservationIgnored let copy: @MainActor (String) -> Void
    @ObservationIgnored let rowsBuilder = RowsBuilder()
    /// The presses of Escape in the conversation, out of the composer, which keeps its own.
    @ObservationIgnored private var escapes = EscapeTracker()
    /// What the reader opened of each tool row, one slot a row, which only that row observes.
    @ObservationIgnored var details: [String: DetailSlot] = [:]
    /// What the reader did with each card, by the id of its entry: the conversation reads it as it
    /// lays the card out, once told it changed.
    @ObservationIgnored var cardStates: [String: CardRowState] = [:]
    /// The question a card asks the user in the sheet of the chat: the confirm of one of its buttons,
    /// or one its element asks.
    public internal(set) var pendingCardConfirmation: PendingCardConfirmation?
    /// The questions of the cards asked so far, which names each.
    @ObservationIgnored var cardQuestions = 0
    /// The card whose question the user declines, while the chat asks them why.
    public internal(set) var pendingDecline: PendingCardDecline?
    /// The cards an answer, a decline or an action is being sent for, by their ids: one at a time.
    @ObservationIgnored var cardsSending: Set<String> = []
    /// The card the reader clicked last, by the id of its entry, which the keys pressed in the
    /// conversation go to (`CardKey`); nil for none.
    @ObservationIgnored var keyedCardID: String?
    /// Runs a command of the element of a card: `CardRows.perform`, which a test replaces to record
    /// what reaches the elements.
    @ObservationIgnored var performElement: ElementCommand = {
        await CardRows.perform($0, entry: $1, state: &$2, context: $3)
    }
    /// The assets of the cards: their bytes once fetched, where each fetch stands, by the id of the
    /// asset, the entries that show each, which are laid out again as it arrives, the images of each
    /// decoded after a layout on the main thread missed them, and the fetches that failed, waiting
    /// for their machine to come back.
    @ObservationIgnored let assetBytes = CardAssetBytes()
    @ObservationIgnored var assetFetches: [String: AssetFetch] = [:]
    @ObservationIgnored var assetEntries: [String: Set<String>] = [:]
    @ObservationIgnored var assetDecodes: [String: Int] = [:]
    @ObservationIgnored var assetRetries: [String: Task<Void, Never>] = [:]
    /// Fetches the bytes of an asset of a card of a session: through the store, which keeps them.
    @ObservationIgnored var fetchAsset: @MainActor (_ sessionID: String, _ assetID: String) async throws -> Data
    /// Writes an asset of a card of a session to a file in clear, for a viewer that reads only files:
    /// through the store, which writes the one copy; nil for a store that keeps no assets.
    @ObservationIgnored var fetchAssetFile:
        @MainActor (_ sessionID: String, _ asset: Hubloo_V1_CardAsset) async throws -> URL?
    /// Shows files in Quick Look, the one at an index first: the conversation holds the panel.
    @ObservationIgnored var showQuickLook: (@MainActor (_ files: [URL], _ selected: Int) -> Void)?
    @ObservationIgnored let logger = Logger(subsystem: "com.hubloo.app", category: "chat")

    /// The chat of the session sessionID. The commands and the history commands default to the
    /// Store; copy writes to the pasteboard; relaunch serves a message relaunching an imported
    /// session; the composer follows settings, those of the app.
    public init(
        sessionID: String, store: Store, commands: (any SessionCommands)? = nil,
        history: (any HistoryCommands)? = nil,
        copy: @escaping @MainActor (String) -> Void = Pasteboard.copy,
        relaunch: Relaunch? = nil, settings: SettingsModel? = nil
    ) {
        self.sessionID = sessionID
        self.store = store
        self.commands = commands ?? store
        self.history = history ?? store
        self.copy = copy
        fetchAsset = { [store] sessionID, assetID in try await store.asset(sessionID, assetID: assetID) }
        fetchAssetFile = { [store] sessionID, asset in try await store.assetFile(sessionID, asset: asset) }
        composer = ComposerModel(sessionID: sessionID, store: store, commands: commands, settings: settings)
        composer.onRewind = { [weak self] in self?.startRewind() }
        composer.waitingCardIDs = { [weak self] in self?.waitingCardIDs ?? [] }
        composer.relaunch = relaunch
        assetBytes.onDecoded { [weak self] assetID in self?.assetDecoded(assetID) }
    }

    // MARK: - What the chat shows

    /// The title the agent gave the session, or the title of an unnamed session as the sidebar
    /// shows it.
    public var title: String {
        store.session(sessionID).map(SessionPresentation.title(of:)) ?? SessionPresentation.untitled
    }

    /// The rows of the open chat: the session's, or the sub-agent's without the messages of the user
    /// waiting or pending. They are built again only when the items, the pending or queued messages,
    /// or the open agent change; the live text never rebuilds them.
    public var rows: RowList {
        let isMain = openedAgent == nil
        // The prompt opens the chat of a sub-agent once its first page came and holds its first
        // items, never above a gap nor before it is known.
        let builder = TranscriptBuilder(
            agentID: openedAgent?.id ?? "",
            pending: isMain ? store.pendingMessages(for: sessionID).map(UserRow.init(pending:)) : [],
            queued: isMain ? composer.queuedMessages : [],
            agentPrompt: openedAgent.map { $0.id == loadedAgent && !hasOlderItems ? $0.prompt : "" } ?? "",
            agentDirectory: isMain ? [:] : agentDirectory.directory(of: items(in: .main)))
        return rowsBuilder.rows(from: rowsSource(in: scope), builder: builder)
    }

    /// The items of scope with the revision of their list, and how it changed since another.
    private func rowsSource(in scope: ItemScope) -> RowsSource {
        let store = store
        let sessionID = sessionID
        guard let items = store.items(for: sessionID, scope: scope) else {
            return RowsSource(items: items(in: scope), revision: nil) { _ in nil }
        }
        return RowsSource(items: items, revision: store.itemsRevision(for: sessionID, scope: scope)) { old in
            store.itemsChange(for: sessionID, scope: scope, since: old)
        }
    }

    /// Whether the agent works: the last text of the conversation is still being written.
    public var isBusy: Bool { composer.isBusy }

    /// Whether Escape pressed in the conversation, out of the composer, stops the agent: in the chat
    /// of the session, outside a rewind, when the composer would stop it.
    public var stopsOnEscape: Bool {
        openedAgent == nil && rewind == nil && !isReadOnly && composer.stopsOnEscape
    }

    /// Whether the chat takes the files dropped on it: its composer shows its text, which a question
    /// of the agent or the rewind replaces, and the chat of a sub-agent or a read-only session lacks.
    public var takesFiles: Bool {
        openedAgent == nil && rewind == nil && !isReadOnly && composer.prompt == nil
    }

    /// Takes an Escape pressed in the conversation, out of the composer: a single press stops the
    /// agent as the composer would, a double press starts the rewind, even once the stop has landed.
    /// It returns whether it took the key, which is left to the views above otherwise.
    @discardableResult
    public func escapeInConversation(at instant: ContinuousClock.Instant = .now) -> Bool {
        guard openedAgent == nil, rewind == nil, !isReadOnly else { return false }
        if escapes.press(at: instant) == .double {
            startRewind()
            return rewind != nil
        }
        guard composer.stopsOnEscape else { return false }
        let composer = composer
        Task { await composer.stop() }
        return true
    }

    /// The text streamed into an item past the text the store holds of it. Only the rows that follow
    /// the live text read it, so the text being written redraws them alone.
    public func liveText(of itemID: String) -> String {
        store.liveState(for: sessionID).text[itemID] ?? ""
    }

    /// The text streaming into items not received yet, in the order of their ids.
    public var streamingTexts: [(id: String, text: String)] {
        let known = rowsBuilder.itemIDs
        return store.liveState(for: sessionID).text
            .filter { !known.contains($0.key) && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    /// Whether older items remain to load above the first row.
    public var hasOlderItems: Bool { store.hasOlderItems(for: sessionID, scope: scope) }

    /// The items of scope the store holds; those of every agent, kept from before the store paged by
    /// agent, stand in for them until the page of the scope comes, filtered once per array.
    func items(in scope: ItemScope) -> [Hubloo_V1_Item] {
        if let items = store.items(for: sessionID, scope: scope) { return items }
        guard let all = store.items(for: sessionID, scope: .all) else { return [] }
        return scopedItems.items(in: scope, of: all)
    }

    /// The items of the open chat taken from those of every agent.
    @ObservationIgnored private let scopedItems = ScopedItems()

    /// The items the open chat pages: the session's own agent's, or the sub-agent's open, never
    /// those of every agent, which a session imported from the history holds by the tens of
    /// thousands after its own.
    public var scope: ItemScope {
        openedAgent.map { .agent($0.id) } ?? .main
    }

    // MARK: - Loading

    /// Loads the latest page of the session; the window marks it read while it is in front. A chat
    /// opened before the app reaches the service of its machine, as when the service restarts with
    /// a new version of the app, tries again every half second, for 30 seconds at most.
    public func load() async {
        loadFailed = false
        for attempt in 0... {
            do {
                // An archived session, opened from a search hit say, is read when it opens.
                if store.session(sessionID) == nil { try await store.fetchSession(sessionID) }
                try await store.loadItems(for: sessionID, scope: .main)
            } catch StoreError.unknownMachine where attempt < machineRetry.tries {
                do { try await Task.sleep(for: machineRetry.delay) } catch { return }
                continue
            } catch {
                loadFailed = true
                logger.error("load a session: \(error.localizedDescription, privacy: .public)")
            }
            break
        }
        if store.session(sessionID)?.imported == true || isReadOnly { try? await store.refreshSession(sessionID) }
    }

    /// The tries of a load while the app has not reached its machine, and the wait before each: 30 s.
    @ObservationIgnored var machineRetry = (tries: 60, delay: Duration.milliseconds(500))

    /// Whether another process, such as the agent in a terminal, still writes the conversation: the
    /// chat shows the read-only mark in place of the composer.
    public var isReadOnly: Bool { SessionPresentation.isReadOnly(sessionID, in: store) }

    /// followLiveness reads the session again every interval while it is read-only, so the composer
    /// comes back once the other process lets go of it: the service says so only when it is asked.
    public func followLiveness(every interval: Duration = .seconds(5)) async {
        while isReadOnly, !Task.isCancelled {
            do { try await Task.sleep(for: interval) } catch { return }
            try? await store.refreshSession(sessionID)
        }
    }

    /// Loads the page before the oldest row, when the list reaches it.
    public func loadOlder() async {
        do {
            try await store.loadOlderItems(for: sessionID, scope: scope)
        } catch {
            logger.error("load older items: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Actions

    /// Gives the session a new title.
    public func rename(_ title: String) async {
        await run {
            try await self.commands.updateSession(
                self.sessionID, title: title, model: nil, effort: nil, permissionMode: nil)
        }
    }

    /// Runs an action of a message of the user.
    public func perform(_ action: UserMessageAction, on row: UserRow) async {
        switch action {
        case .copy:
            copy(row.text)
        case .edit:
            // The conversation goes back to just before the message, which comes back to the
            // composer to edit and send again, followed by the queued messages that left with it;
            // the files stay as they are.
            var dropped: [String] = []
            if let itemID = row.itemID {
                guard row.canGoBack else { return }
                do {
                    dropped = try await history.rewind(sessionID, to: itemID, scope: .conversation)
                } catch {
                    refused(error, Self.editRefused)
                    return
                }
            }
            // The service keeps the previews of the images of a message, never the images: the
            // message comes back with its previews, which go as its images if it is sent again.
            composer.edit(row.text, images: row.images.map { .data($0.data) })
            composer.restore(dropped)
        case .rewind:
            guard row.canGoBack, var state = RewindState(candidates: rewindCandidates) else { return }
            state.move(
                by: (state.candidates.firstIndex { $0.id == row.id } ?? state.selectedIndex) - state.selectedIndex)
            state.isConfirming = true
            rewind = state
        case .fork:
            guard row.canGoBack, let itemID = row.itemID else { return }
            await run(refusal: Self.forkRefused) {
                let forked = try await self.history.fork(self.sessionID, from: itemID)
                self.onFork?(forked)
            }
        }
    }

    // MARK: - Rewind

    private var rewindCandidates: [UserRow] {
        rows.compactMap { row in
            if case .user(let user) = row, user.canGoBack { return user }
            return nil
        }
    }

    /// Starts the rewind: the chat fades but for the messages of the user, the last one chosen.
    public func startRewind() {
        guard openedAgent == nil else { return }
        rewind = RewindState(candidates: rewindCandidates)
    }

    /// ↑ and ↓: chooses an earlier or a later message.
    public func moveRewind(by offset: Int) {
        rewind?.move(by: offset)
    }

    /// Return: the dock asks what to restore.
    public func confirmRewind() {
        rewind?.isConfirming = true
    }

    /// Escape, or Annuler: leaves the rewind.
    public func cancelRewind() {
        rewind = nil
    }

    /// Rewinds to the chosen message, restoring what scope says. The messages queued for the agent
    /// that left with the conversation come back to the composer, to send again or not.
    public func performRewind(_ scope: RewindScope) async {
        guard let target = rewind?.selected, let itemID = target.itemID else { return }
        rewind = nil
        await run(refusal: Self.rewindRefused) {
            let dropped = try await self.history.rewind(self.sessionID, to: itemID, scope: scope)
            self.composer.restore(dropped)
        }
    }

    /// Dismisses the failure shown.
    public func dismissFailure() {
        failure = nil
    }

    static var editRefused: String {
        String(localized: "Couldn’t go back to this message to edit it.", bundle: #bundle)
    }
    static var forkRefused: String { String(localized: "Couldn’t fork from this message.", bundle: #bundle) }
    static var rewindRefused: String { String(localized: "Couldn’t go back to this message.", bundle: #bundle) }

    /// run runs a command; when given, refusal is the failure shown if it fails.
    func run(refusal: String? = nil, _ command: @MainActor () async throws -> Void) async {
        do {
            try await command()
        } catch {
            if let refusal {
                refused(error, refusal)
            } else {
                logger.error("run a chat command: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// refused shows message for a command that failed with error.
    private func refused(_ error: any Error, _ message: String) {
        logger.error("run a chat command: \(error.localizedDescription, privacy: .public)")
        failure = message
    }
}

/// Pasteboard writes the text a message action copies.
public enum Pasteboard {
    @MainActor
    public static func copy(_ text: String) {
        #if canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #else
            UIPasteboard.general.string = text
        #endif
    }
}
