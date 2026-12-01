import DesignSystem
import Foundation
import Kit
import Observation

/// SessionFocus tells which sessions the user looks at: those the window shows, side by side or
/// alone, while the window is in front. The notifications leave those sessions alone.
@MainActor
public protocol SessionFocus: AnyObject {
    /// selectedSessionID is the session open in the window, the active chat of its group, nil on
    /// the new session.
    var selectedSessionID: String? { get }
    /// shownSessionIDs are the sessions the window shows, side by side or alone, empty on the new
    /// session.
    var shownSessionIDs: [String] { get }
    /// isWindowActive says the window is the key window of the active app.
    var isWindowActive: Bool { get }
}

/// Navigation is what the window shows: the session open in the centre or the new session, the groups
/// of chats and the one shown, the view of the sidebar, the project opened in it, whether the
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

    /// MainChatRequest asks the chat of a session to show the conversation of the session's own
    /// agent rather than the chat of a sub-agent open in it. Each request differs from the one
    /// before, even for the same session.
    public struct MainChatRequest: Equatable, Sendable {
        /// sessionID is the session whose conversation shows.
        public let sessionID: String
        /// serial tells the request from the one before.
        let serial: Int
    }

    /// ComposerFocusRequest asks the composer of a session for the focus of the keyboard: the
    /// active chat that the keys moved to, or a chat just placed in a group. Each request differs from
    /// the one before, even for the same session.
    public struct ComposerFocusRequest: Equatable, Sendable {
        /// sessionID is the session whose composer takes the focus.
        public let sessionID: String
        /// serial tells the request from the one before.
        let serial: Int
    }

    /// selection is what the centre shows: a session of a group shows its group, of which it is the
    /// active chat.
    public var selection: Selection {
        didSet {
            if case .session(let id) = selection { updateGroups { $0.activate(id) } }
        }
    }
    /// groups are the groups of chats, kept on this Mac between launches.
    public private(set) var groups: ChatGroups
    /// sidebarMode is the view of the sidebar.
    public var sidebarMode: SidebarMode
    /// openProject is the key of the project whose sessions the Projets view shows, nil for the list
    /// of the projects.
    public var openProject: String?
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
        isInspectorShown = defaults?.object(forKey: Self.inspectorShownKey) as? Bool ?? true
        self.groups =
            defaults?.data(forKey: Self.chatGroupsKey).flatMap { try? JSONDecoder().decode(ChatGroups.self, from: $0) }
            ?? groups
        if case .session(let id) = selection { self.groups.activate(id) }
    }

    /// selectedSessionID is the session open in the centre, nil on the new session.
    public var selectedSessionID: String? {
        if case .session(let id) = selection { return id }
        return nil
    }

    /// inspectedSessionID is the session whose inspector shows: the one open, while the inspector is
    /// not hidden.
    public var inspectedSessionID: String? {
        isInspectorShown ? selectedSessionID : nil
    }

    /// shownGroup is the group of the session open, which the centre shows side by side; nil for a
    /// session alone or the new session.
    public var shownGroup: ChatGroup? {
        selectedSessionID.flatMap { groups.group(of: $0) }
    }

    /// shownSessionIDs are the sessions the centre shows, from left to right: those of the group
    /// shown, or the session open alone.
    public var shownSessionIDs: [String] {
        shownGroup?.sessionIDs ?? selectedSessionID.map { [$0] } ?? []
    }

    /// canToggleInspector says the window has an inspector to hide or show: a session is open.
    public var canToggleInspector: Bool {
        selectedSessionID != nil
    }

    /// toggleInspector hides the inspector, or shows it again, and keeps the choice for the next
    /// launches.
    public func toggleInspector() {
        isInspectorShown.toggle()
        defaults?.set(isInspectorShown, forKey: Self.inspectorShownKey)
    }

    /// startNewSession shows the empty session of ⌘N, its field ready for the first message.
    public func startNewSession() {
        selection = .newSession
        newSessionFocusRequest += 1
    }

    /// open shows the session sessionID.
    public func open(_ sessionID: String) {
        selection = .session(sessionID)
    }

    /// openMainChat shows the session sessionID on the conversation of its own agent, closing the
    /// chat of a sub-agent left open in it.
    public func openMainChat(_ sessionID: String) {
        selection = .session(sessionID)
        mainChatRequest = MainChatRequest(sessionID: sessionID, serial: (mainChatRequest?.serial ?? 0) + 1)
    }

    /// activate makes the chat of the session sessionID the active one of the group shown: the
    /// inspector, the shortcuts and the Session menu follow it. focus gives the keyboard to its
    /// composer, as a key that moves to it does; a click leaves the focus where it lands.
    public func activate(_ sessionID: String, focus: Bool = false) {
        if selectedSessionID != sessionID { selection = .session(sessionID) }
        if focus { focusComposer(of: sessionID) }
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
    /// longer holds, or holds archived, is passed over.
    public func leave(_ sessionID: String, session: (String) -> Hubloo_V1_Session?) {
        guard selectedSessionID == sessionID else { return }
        if groups.group(of: sessionID) != nil {
            leaveGroup(sessionID)
            return
        }
        let others = visibleSessionIDs.filter { $0 != sessionID }
        if let next = Self.mostRecent(of: others, session: session) {
            selection = .session(next)
        } else {
            startNewSession()
        }
    }

    /// mostRecent returns the session of ids that changed last, among those session gives not
    /// archived, the first by id of those that changed at the same time, as Récents orders them.
    public static func mostRecent(of ids: [String], session: (String) -> Hubloo_V1_Session?) -> String? {
        var latest: (id: String, change: Date)?
        for id in ids {
            guard let candidate = session(id), !candidate.archived else { continue }
            let change = candidate.lastChange
            if let best = latest, best.change > change || (best.change == change && best.id < id) { continue }
            latest = (id, change)
        }
        return latest?.id
    }

    /// place puts the session sessionID on side of the chat target, in the group of target or in a
    /// group the two form, and opens it there as the active chat, its composer taking the focus. It
    /// returns what it did.
    @discardableResult
    public func place(_ sessionID: String, beside target: String, side: ChatGroups.Side) -> ChatGroups.Placement {
        var placement = ChatGroups.Placement.none
        updateGroups { placement = $0.place(sessionID, beside: target, side: side) }
        if placement != .none { activate(sessionID, focus: true) }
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
        sidebarMode = .search
        searchFocusRequest += 1
    }

    /// step opens the session before or after the open one in the sidebar. From the new session, or
    /// a session the sidebar does not list, it opens the first or the last one; at an end, it stays.
    public func step(_ direction: Direction) {
        guard let target = Self.adjacent(to: selectedSessionID, in: visibleSessionIDs, direction) else { return }
        selection = .session(target)
    }

    /// adjacent returns the id after or before current in ids, as step moves.
    public static func adjacent(to current: String?, in ids: [String], _ direction: Direction) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else {
            return direction == .next ? ids.first : ids.last
        }
        switch direction {
        case .previous: return ids[max(index - 1, 0)]
        case .next: return ids[min(index + 1, ids.count - 1)]
        }
    }
}

extension SessionChange {
    /// movesReaderOff says the change takes its session from under the reader: the store forgot
    /// it, or the user archived it. An archive the service made on its own leaves the reader where
    /// they are, and an archived session the store reads, or reads again, was not listed before.
    public var movesReaderOff: Bool {
        guard let current else { return true }
        return current.archived && !current.archivedAutomatically && previous?.archived == false
    }
}
