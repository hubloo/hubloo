import DesignSystem
import Foundation
import Kit
import Observation

/// Navigation is what the window shows: the session open in the centre or the new session, the groups
/// of chats and the one shown, the view of the sidebar, the folder opened in it, whether the
/// inspector shows. It is the state of the interface alone; the state of the sessions lives in the
/// Kit store. The app creates one, and it is the SessionFocus of the app.
@MainActor @Observable
public final class Navigation: SessionFocus {
    /// Selection is what the centre of the window shows.
    public enum Selection: Hashable, Sendable {
        /// The empty session of ⌘N, without an inspector.
        case newSession
        /// The session of the given id, with its inspector.
        case session(String)
    }

    /// Direction is a step through the sessions of the sidebar, as ⌘↑ and ⌘↓ take it.
    public enum Direction: Sendable {
        case previous
        case next
    }

    /// selection is what the centre shows: a session of a group shows its group, of which it is the
    /// active chat. The chat beside of ⌘D shows beside the session it was opened from whenever that
    /// session shows, and waits while it does not.
    public var selection: Selection {
        didSet {
            if case .session(let id) = selection { updateGroups { $0.activate(id) } }
            isDraftActive = false
            newSessionTask = nil
            tasks.openedChatID = nil
        }
    }
    /// newSessionTask is the task the new session of ⌘N is a chat of, until its message is sent or
    /// another place opens; nil for an ordinary one.
    public private(set) var newSessionTask: TaskChat?
    /// newSessionHandsOver says the first message of the new session left: the chat it opens shows under
    /// it, where any other takes its place at once.
    public var newSessionHandsOver = false
    /// draft is the new chat ⌘D opened beside a chat, until its first message makes it a session of
    /// the group, it is closed, or ⌘D opens one beside another chat.
    public private(set) var draft: ChatDraft?
    /// draftTexts are what is written in the chat beside of each session, by the id of that session,
    /// until it is sent or closed, and in the small chat of each task before its first message, by the
    /// id of the task: one that leaves the screen, or a chat beside that ⌘D opens again, gets its text
    /// back, until the app quits.
    @ObservationIgnored public var draftTexts: [String: String] = [:]
    /// tasks is what the window shows of the tasks, which take the place of the chats while they show.
    public let tasks: TaskNavigation
    /// composerDrafts are what is written in the composer of each session and not sent: a chat
    /// that leaves the screen gets its text, its pastes and its images back as it shows again, until
    /// they are sent, its session is deleted or archived by the user, or the app quits.
    public let composerDrafts = ComposerDrafts()
    /// isDraftActive says the chat beside is the active chat: the keys go to it, and the inspector
    /// has nothing to show.
    public private(set) var isDraftActive = false
    /// lastPlaced is the last session placed in a group, which the window writes in the manual order
    /// so the row of its group stays put.
    public private(set) var lastPlaced: Placed?
    /// chatsThatFit is how many chats the screen of the window holds side by side, which the window
    /// keeps up to date; a placement past it is refused.
    @ObservationIgnored public var chatsThatFit = Int.max
    /// groups are the groups of chats, kept on this Mac between launches.
    public private(set) var groups: ChatGroups
    /// sidebarMode is the view of the sidebar.
    public var sidebarMode: SidebarMode
    /// openFolder is the id of the folder whose sessions the Folders view shows, nil for the list of
    /// the folders.
    public var openFolder: String?
    /// visibleSessionIDs are the sessions the sidebar lists, in their order, for ⌘↑ and ⌘↓, and to
    /// take the place of the session open once it leaves.
    public var visibleSessionIDs: [String] = []
    /// isWindowActive says the window is the key window of the active app; the window keeps it up to
    /// date.
    public var isWindowActive = false
    /// searchFocusRequest goes up each time ⌘K asks the search field for the focus.
    public private(set) var searchFocusRequest = 0
    /// newSessionFocusRequest goes up each time the new session is asked for, ⌘N or the "+", so
    /// its field takes the focus back even where the new session already shows.
    public private(set) var newSessionFocusRequest = 0
    /// newSessionDrop is the last drop of files anywhere on the window while it shows the new session
    /// of ⌘N, until the new session takes it (takeNewSessionDrop).
    public private(set) var newSessionDrop: FilesDrop?
    /// newSessionTakesFiles says the new session of ⌘N takes the files dropped on the window: its
    /// message has not left. The new session keeps it up to date.
    public var newSessionTakesFiles = true
    /// isDraggingFilesOverNewSession says files dragged over the window hover it while it shows the
    /// new session of ⌘N, which shows where they will land.
    public var isDraggingFilesOverNewSession = false
    /// lastDropSerial is the serial of the last drop on the window.
    @ObservationIgnored private var lastDropSerial = 0
    /// mainChatRequest is the last request for the conversation of a session, which the chat of
    /// that session follows.
    public private(set) var mainChatRequest: MainChatRequest?
    /// composerFocusRequest is the last request for the focus of a composer, which the composer of
    /// that session follows.
    public private(set) var composerFocusRequest: ComposerFocusRequest?
    /// draggedSessionID is the session the last drag within the window carried (SessionDrag): the
    /// places it hovers read it to say what a drop would do. Nothing draws from it.
    @ObservationIgnored public var draggedSessionID: String?
    /// isDraggingTitle says that drag started on the title of a chat, which the sidebar takes to put
    /// its session out of its group; a row of the sidebar dragged leaves its group be.
    @ObservationIgnored public var isDraggingTitle = false
    /// isInspectorShown says the inspector of an open session shows: the user hides it, and shows it
    /// again, with the button at the end of the header row or ⌥⌘I.
    public private(set) var isInspectorShown: Bool
    /// lastDraftID is the id of the last chat beside opened.
    @ObservationIgnored private var lastDraftID: Int?
    /// defaults keep isInspectorShown between launches; nil keeps it in memory alone.
    @ObservationIgnored private let defaults: UserDefaults?

    /// inspectorShownKey is the key of isInspectorShown in the defaults.
    public static let inspectorShownKey = "hubloo.window.inspectorShown"
    /// chatGroupsKey is the key of the groups of chats in the defaults.
    public static let chatGroupsKey = "hubloo.window.chatGroups"

    /// Navigation starts on the given selection and view of the sidebar, the inspector shown and the
    /// groups of chats as defaults kept them, or as given when they keep nothing.
    public init(
        selection: Selection = .newSession, sidebarMode: SidebarMode = .inProgress, groups: ChatGroups = ChatGroups(),
        defaults: UserDefaults? = nil
    ) {
        self.selection = selection
        self.sidebarMode = sidebarMode
        self.defaults = defaults
        tasks = TaskNavigation(defaults: defaults)
        isInspectorShown = defaults?.object(forKey: Self.inspectorShownKey) as? Bool ?? true
        self.groups =
            defaults?.data(forKey: Self.chatGroupsKey).flatMap { try? JSONDecoder().decode(ChatGroups.self, from: $0) }
            ?? groups
        if case .session(let id) = selection { self.groups.activate(id) }
        tasks.onShow = { [weak self] in self?.newSessionTask = nil }
    }

    /// selectedSessionID is the session open in the centre, nil on the new session.
    public var selectedSessionID: String? {
        if case .session(let id) = selection { return id }
        return nil
    }

    /// inspectedSessionID is the session whose inspector shows: the one open, while the inspector is
    /// not hidden and the chat beside, which has no session yet, is not the active chat.
    public var inspectedSessionID: String? {
        isInspectorShown && !isDraftActive ? selectedSessionID : nil
    }

    /// shownColumns are the chats the centre shows, from left to right: the sessions shown, and the
    /// chat beside right after the session it was opened from.
    public var shownColumns: [ChatColumn] {
        var columns = shownSessionIDs.map(ChatColumn.session)
        if let draft, let index = columns.firstIndex(of: .session(draft.anchorSessionID)) {
            columns.insert(.draft(draft), at: index + 1)
        }
        return columns
    }

    /// activeColumn is the active chat among shownColumns, nil while the window shows none.
    public var activeColumn: ChatColumn? {
        guard !tasks.isShown else { return nil }
        if isDraftActive, let draft { return .draft(draft) }
        return selectedSessionID.map(ChatColumn.session)
    }

    /// fits says the screen of the window holds that many chats side by side.
    public func fits(chats: Int) -> Bool {
        chats <= chatsThatFit
    }

    /// shownGroup is the group of the session open, which the centre shows side by side; nil for a
    /// session alone or the new session.
    public var shownGroup: ChatGroup? {
        selectedSessionID.flatMap { groups.group(of: $0) }
    }

    /// shownSessionIDs are the sessions the centre shows, from left to right: those of the group
    /// shown, or the session open alone; none while it shows the tasks.
    public var shownSessionIDs: [String] {
        guard !tasks.isShown else { return [] }
        return shownGroup?.sessionIDs ?? selectedSessionID.map { [$0] } ?? []
    }

    /// toggleInspector hides the last column of the window, or shows it again, and keeps the choice
    /// for the next launches: the inspector, or the small chat beside the page of a task.
    public func toggleInspector() {
        guard !tasks.isShown else { return tasks.toggleChat() }
        isInspectorShown.toggle()
        defaults?.set(isInspectorShown, forKey: Self.inspectorShownKey)
    }

    /// startNewSession shows the empty session of ⌘N, its field ready for the first message, which
    /// makes it a chat of task when given.
    public func startNewSession(for task: TaskChat? = nil) {
        tasks.isShown = false
        newSessionHandsOver = false
        selection = .newSession
        newSessionTask = task
        newSessionFocusRequest += 1
    }

    /// dropOnNewSession hands the new session of ⌘N the files dropped on the window.
    public func dropOnNewSession(_ files: DroppedFiles) {
        lastDropSerial += 1
        newSessionDrop = FilesDrop(files: files, serial: lastDropSerial)
    }

    /// takeNewSessionDrop gives the new session of ⌘N the files of the last drop on the window, once:
    /// the window keeps no image of it.
    public func takeNewSessionDrop() -> DroppedFiles? {
        defer { newSessionDrop = nil }
        return newSessionDrop?.files
    }

    /// open shows the session sessionID, its composer taking the focus even where its chat shows.
    public func open(_ sessionID: String) {
        tasks.isShown = false
        selection = .session(sessionID)
        focusComposer(of: sessionID)
    }

    /// openMainChat opens the session sessionID on the conversation of its own agent, closing the
    /// chat of a sub-agent left open in it.
    public func openMainChat(_ sessionID: String) {
        open(sessionID)
        mainChatRequest = MainChatRequest(sessionID: sessionID, serial: (mainChatRequest?.serial ?? 0) + 1)
    }

    /// activate makes the chat of the session sessionID the active one of the group shown: the
    /// inspector, the shortcuts and the Session menu follow it. focus gives the keyboard to its
    /// composer, as a key that moves to it does; a click leaves the focus where it lands.
    public func activate(_ sessionID: String, focus: Bool = false) {
        if selectedSessionID != sessionID { selection = .session(sessionID) }
        isDraftActive = false
        if focus { focusComposer(of: sessionID) }
    }

    /// openDraft opens a new chat beside the active one, on machineID and folder, as its active chat,
    /// its field taking the focus and the text left in it; it gives the focus back to the one already
    /// open beside the active chat. Nothing opens without a session open, nor where the screen holds
    /// no chat more; it says whether a chat beside shows.
    @discardableResult
    public func openDraft(machineID: String?, folder: String?) -> Bool {
        guard let anchor = selectedSessionID else { return false }
        if draft?.anchorSessionID != anchor {
            guard fits(chats: shownSessionIDs.count + 1) else { return false }
            draft = ChatDraft(
                id: (lastDraftID ?? 0) + 1, anchorSessionID: anchor, machineID: machineID, folder: folder)
            lastDraftID = draft?.id
        }
        activateDraft(focus: true)
        return true
    }

    /// activateDraft makes the chat beside the active chat; focus gives its field the keyboard.
    public func activateDraft(focus: Bool = false) {
        guard let draft else { return }
        isDraftActive = true
        if focus { focusComposer(of: draft.focusKey) }
    }

    /// closeDraft closes the chat beside, with what is written in it, the session it was opened from
    /// active again.
    public func closeDraft() {
        guard let draft else { return }
        self.draft = nil
        draftTexts[draft.anchorSessionID] = nil
        activate(draft.anchorSessionID, focus: true)
    }

    /// fillDraft makes the session sessionID, which the first message of the chat beside draft
    /// created, a chat of the group of the session draft was opened from, where the chat beside stood.
    public func fillDraft(_ draft: ChatDraft, with sessionID: String) {
        guard self.draft == draft else { return }
        self.draft = nil
        draftTexts[draft.anchorSessionID] = nil
        isDraftActive = false
        place(sessionID, beside: draft.anchorSessionID, side: .trailing)
    }

    /// stepChat makes the chat before or after the active one active, as ⌘⌥← and ⌘⌥→ do, its field
    /// taking the focus; it stays at an end.
    public func stepChat(_ direction: ChatGroups.Direction) {
        guard let target = adjacentColumn(direction) else { return }
        switch target {
        case .session(let id): activate(id, focus: true)
        case .draft: activateDraft(focus: true)
        }
    }

    /// adjacentColumn is the chat before or after the active one, nil at an end.
    public func adjacentColumn(_ direction: ChatGroups.Direction) -> ChatColumn? {
        let columns = shownColumns
        guard let active = activeColumn, let index = columns.firstIndex(of: active) else { return nil }
        let next = direction == .previous ? index - 1 : index + 1
        return columns.indices.contains(next) ? columns[next] : nil
    }

    /// focusComposer gives the focus of the keyboard to the composer of the session sessionID.
    public func focusComposer(of sessionID: String) {
        composerFocusRequest = ComposerFocusRequest(
            sessionID: sessionID, serial: (composerFocusRequest?.serial ?? 0) + 1)
    }

    /// followRemovals moves off the session open each time the store takes it out of the sidebar,
    /// until the task that runs it is cancelled: see follow(_:session:).
    public func followRemovals(of store: Store) async {
        for await change in store.sessionChanges() {
            follow(change, session: store.session)
        }
    }

    /// follow moves off the session open when change takes it from under the reader: deleted, gone
    /// with its machine, or archived by the user, here or on another device. A session the service
    /// archived on its own, as its pull request merged, stays open, as does an archived session the
    /// store reads on demand, such as one opened from a search hit. session gives the sessions the
    /// store holds, among which the one that takes its place.
    public func follow(_ change: SessionChange, session: (String) -> Hubloo_V1_Session?) {
        guard change.movesReaderOff else { return }
        leave(change.sessionID, session: session)
    }

    /// leave moves off the session sessionID when it is the one open: to its neighbour in its group,
    /// which it leaves, else to the most recent of the other sessions the sidebar lists, or to the
    /// new session when it lists no other. session gives the sessions the store holds: one it no
    /// longer holds, or holds archived, is passed over. The chat beside of the session goes with it,
    /// and so does what was written in it and in the composer of the session. The tasks stay shown.
    public func leave(_ sessionID: String, session: (String) -> Hubloo_V1_Session?) {
        if draft?.anchorSessionID == sessionID { draft = nil }
        draftTexts[sessionID] = nil
        composerDrafts.forget(sessionID)
        guard selectedSessionID == sessionID else { return }
        if groups.group(of: sessionID) != nil {
            leaveGroup(sessionID)
            return
        }
        let others = visibleSessionIDs.filter { $0 != sessionID }
        if let next = Self.mostRecent(of: others, session: session) {
            selection = .session(next)
        } else if tasks.isShown {
            selection = .newSession
        } else {
            startNewSession()
        }
    }

    /// place puts the session sessionID on side of the chat target, in the group of target or in a
    /// group the two form, and opens it there as the active chat, its composer taking the focus. It
    /// returns what it did.
    @discardableResult
    public func place(_ sessionID: String, beside target: String, side: ChatGroups.Side) -> ChatGroups.Placement {
        var placement = ChatGroups.Placement.none
        updateGroups { placement = $0.place(sessionID, beside: target, side: side) }
        if placement != .none { activate(sessionID, focus: true) }
        if placement == .create || placement == .add {
            lastPlaced = Placed(sessionID: sessionID, serial: (lastPlaced?.serial ?? 0) + 1)
        }
        return placement
    }

    /// leaveGroup takes the session sessionID out of its group, its agent going on alone. When it
    /// was the active chat, its neighbour in the group takes its place and the focus, alone once the
    /// group dissolves.
    public func leaveGroup(_ sessionID: String) {
        guard let neighbour = groups.group(of: sessionID)?.neighbour(of: sessionID) else { return }
        updateGroups { $0.remove(sessionID) }
        if selectedSessionID == sessionID { activate(neighbour, focus: true) }
    }

    /// dissolveGroup undoes the group id, each of its sessions going on alone: the active chat stays
    /// open, alone.
    public func dissolveGroup(_ id: String) {
        updateGroups { $0.dissolve(id) }
    }

    /// forget takes sessionIDs out of their groups, gone or archived: the window moves off them on
    /// its own.
    public func forget(_ sessionIDs: some Sequence<String>) {
        updateGroups { $0.remove(sessionIDs) }
    }

    /// updateGroups applies change to the groups and keeps them in the defaults when it changed them.
    private func updateGroups(_ change: (inout ChatGroups) -> Void) {
        var next = groups
        change(&next)
        guard next != groups else { return }
        groups = next
        guard let defaults else { return }
        if next.isEmpty {
            defaults.removeObject(forKey: Self.chatGroupsKey)
        } else if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Self.chatGroupsKey)
        }
    }

    /// focusSearch opens the search of the sidebar and gives its field the focus.
    public func focusSearch() {
        tasks.isShown = false
        sidebarMode = .search
        searchFocusRequest += 1
    }
}
