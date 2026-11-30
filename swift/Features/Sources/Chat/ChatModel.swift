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
    public private(set) var openedAgent: AgentEntry?
    /// The rewind in progress.
    public private(set) var rewind: RewindState?
    /// The tool rows whose detail is open, by the id of their entry. The model keeps them rather than
    /// the rows, so a row rebuilt as its call runs, or dropped by the lazy list, stays as it was.
    public var openDetails: Set<String> { Set(details.filter(\.value.isOpen).keys) }
    /// failure says, in the words of the user, why the last action on a message was refused; nil
    /// once the user dismissed it.
    public private(set) var failure: String?
    /// Whether the last load of the conversation failed: the chat offers to try again.
    public private(set) var loadFailed = false
    /// What opens a session forked from a message.
    @ObservationIgnored public var onFork: (@MainActor (String) -> Void)?
    /// What the list does just before a detail opens or closes: it holds its rows where they are, so
    /// the row clicked stays under the pointer.
    @ObservationIgnored var willToggleDetail: (@MainActor () -> Void)?

    @ObservationIgnored let store: Store
    @ObservationIgnored let commands: any SessionCommands
    @ObservationIgnored let history: any HistoryCommands
    @ObservationIgnored let copy: @MainActor (String) -> Void
    @ObservationIgnored private var rowsCache: RowsCache?
    /// The presses of Escape in the conversation, out of the composer, which keeps its own.
    @ObservationIgnored private var escapes = EscapeTracker()
    /// Whether the detail of each tool row is open, one slot a row, which only that row observes.
    @ObservationIgnored private var details: [String: DetailSlot] = [:]
    @ObservationIgnored private let logger = Logger(subsystem: "com.hubloo.app", category: "chat")

    /// The chat of the session sessionID. The commands and the history commands default to the
    /// Store, the outbox to the one of the app; copy writes to the pasteboard; relaunch serves a
    /// message relaunching an imported session; the composer follows settings, those of the app.
    public init(
        sessionID: String, store: Store, outbox: ComposerOutbox, commands: (any SessionCommands)? = nil,
        history: (any HistoryCommands)? = nil,
        copy: @escaping @MainActor (String) -> Void = Pasteboard.copy,
        relaunch: Relaunch? = nil, settings: SettingsModel? = nil
    ) {
        self.sessionID = sessionID
        self.store = store
        self.commands = commands ?? store
        self.history = history ?? store
        self.copy = copy
        composer = ComposerModel(
            sessionID: sessionID, store: store, outbox: outbox, commands: commands, settings: settings)
        composer.onRewind = { [weak self] in self?.startRewind() }
        composer.relaunch = relaunch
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
    public var rows: [TranscriptRow] {
        let isMain = openedAgent == nil
        let key = RowsKey(
            items: store.items(for: sessionID) ?? [], agentID: openedAgent?.id ?? "",
            pending: isMain ? store.pendingMessages(for: sessionID).map(UserRow.init(pending:)) : [],
            queued: isMain ? composer.queuedMessages : [])
        if let cached = rowsCache, cached.key == key { return cached.rows }
        let state = ChatSignposts.signposter.beginInterval("BuildTranscript")
        defer { ChatSignposts.signposter.endInterval("BuildTranscript", state) }
        let rows = TranscriptBuilder(agentID: key.agentID, pending: key.pending, queued: key.queued)
            .rows(for: key.items)
        rowsCache = RowsCache(key: key, rows: rows, itemIDs: Set(key.items.map(\.id)))
        return rows
    }

    /// Whether the agent works: the last text of the conversation is still being written.
    public var isBusy: Bool { composer.isBusy }

    /// Whether Escape pressed in the conversation, out of the composer, stops the agent: in the chat
    /// of the session, outside a rewind, when the composer would stop it.
    public var stopsOnEscape: Bool {
        openedAgent == nil && rewind == nil && !isReadOnly && composer.stopsOnEscape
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

    /// The text streamed into an item since it last changed. Only the rows that follow the live text
    /// read it, so the text being written redraws them alone.
    public func liveText(of itemID: String) -> String {
        store.liveState(for: sessionID).text[itemID] ?? ""
    }

    /// The text streaming into items not received yet, in the order of their ids.
    public var streamingTexts: [(id: String, text: String)] {
        let known = rowsCache?.itemIDs ?? []
        return store.liveState(for: sessionID).text
            .filter { !known.contains($0.key) && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    /// Whether older items remain to load above the first row.
    public var hasOlderItems: Bool { store.hasOlderItems(for: sessionID) }

    // MARK: - Loading

    /// Loads the latest page of the session; the window marks it read while it is in front.
    public func load() async {
        loadFailed = false
        do {
            try await store.loadItems(for: sessionID)
        } catch {
            loadFailed = true
            logger.error("load a session: \(error.localizedDescription, privacy: .public)")
        }
        if store.session(sessionID)?.imported == true || isReadOnly { try? await store.refreshSession(sessionID) }
    }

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
            try await store.loadOlderItems(for: sessionID)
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
            composer.edit(row.text)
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

    /// Opens the chat of a sub-agent.
    public func openAgent(_ agentID: String) {
        openedAgent = TranscriptBuilder.agents(in: store.items(for: sessionID) ?? [])[agentID]
    }

    /// Goes back to the chat of the session.
    public func closeAgent() {
        openedAgent = nil
    }

    /// Whether the detail of a tool row is open. A row observes its own detail alone, so a click
    /// redraws the row clicked and none other.
    public func isDetailOpen(_ entryID: String) -> Bool {
        detail(entryID).isOpen
    }

    /// Opens the detail of a tool row, or closes it when it is open.
    public func toggleDetail(_ entryID: String) {
        willToggleDetail?()
        detail(entryID).isOpen.toggle()
    }

    private func detail(_ entryID: String) -> DetailSlot {
        if let slot = details[entryID] { return slot }
        let slot = DetailSlot()
        details[entryID] = slot
        return slot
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

    static let editRefused = "Impossible de revenir à ce message pour le modifier."
    static let forkRefused = "Impossible de repartir de ce message."
    static let rewindRefused = "Impossible de revenir à ce message."

    /// run runs a command; when given, refusal is the failure shown if it fails.
    private func run(refusal: String? = nil, _ command: @MainActor () async throws -> Void) async {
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

/// DetailSlot is what the row of a tool observes of its detail.
@MainActor @Observable
private final class DetailSlot {
    var isOpen = false
}

/// RowsKey is what the rows of a chat are built from.
private struct RowsKey: Equatable {
    let items: [Hubloo_V1_Item]
    let agentID: String
    let pending: [UserRow]
    let queued: [QueuedMessage]
}

/// RowsCache keeps the rows last built and the items they came from.
private struct RowsCache {
    let key: RowsKey
    let rows: [TranscriptRow]
    let itemIDs: Set<String>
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
