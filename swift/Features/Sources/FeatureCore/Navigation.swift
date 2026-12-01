import DesignSystem
import Foundation
import Observation

/// SessionFocus tells which session the user looks at: the one open in the window, while the window
/// is in front. The notifications leave that session alone.
@MainActor
public protocol SessionFocus: AnyObject {
    /// selectedSessionID is the session open in the window, nil on the new session.
    var selectedSessionID: String? { get }
    /// isWindowActive says the window is the key window of the active app.
    var isWindowActive: Bool { get }
}

/// Navigation is what the window shows: the session open in the centre or the new session, the view
/// of the sidebar, the project opened in it. It is the state of the interface alone; the state of the
/// sessions lives in the Kit store. The app creates one, and it is the SessionFocus of the app.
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

    /// selection is what the centre shows.
    public var selection: Selection
    /// sidebarMode is the view of the sidebar.
    public var sidebarMode: SidebarMode
    /// openProject is the key of the project whose sessions the Projets view shows, nil for the list
    /// of the projects.
    public var openProject: String?
    /// visibleSessionIDs are the sessions the sidebar lists, in their order, for ⌘↑ and ⌘↓.
    public var visibleSessionIDs: [String] = [] {
        didSet { if oldValue != visibleSessionIDs { previousVisibleSessionIDs = oldValue } }
    }
    /// previousVisibleSessionIDs are the sessions the sidebar listed before its last change: the
    /// place of a session gone may be known by them alone.
    @ObservationIgnored private var previousVisibleSessionIDs: [String] = []
    /// isWindowActive says the window is the key window of the active app; the window keeps it up to
    /// date.
    public var isWindowActive = false
    /// searchFocusRequest goes up each time ⌘K asks the search field for the focus.
    public private(set) var searchFocusRequest = 0
    /// mainChatRequest is the last request for the conversation of a session, which the chat of
    /// that session follows.
    public private(set) var mainChatRequest: MainChatRequest?

    /// Navigation starts on the given selection and view of the sidebar.
    public init(selection: Selection = .newSession, sidebarMode: SidebarMode = .inProgress) {
        self.selection = selection
        self.sidebarMode = sidebarMode
    }

    /// selectedSessionID is the session open in the centre, nil on the new session.
    public var selectedSessionID: String? {
        if case .session(let id) = selection { return id }
        return nil
    }

    /// startNewSession shows the empty session of ⌘N.
    public func startNewSession() {
        selection = .newSession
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

    /// leave moves off the session sessionID, gone from the store, when it is the one open: to the
    /// session after it in the sidebar, or the one before it at the end of the list, or to the new
    /// session when the sidebar lists no other.
    public func leave(_ sessionID: String) {
        guard selectedSessionID == sessionID else { return }
        let order = visibleSessionIDs.contains(sessionID) ? visibleSessionIDs : previousVisibleSessionIDs
        if let next = Self.successor(of: sessionID, in: order, among: Set(visibleSessionIDs)) {
            selection = .session(next)
        } else {
            startNewSession()
        }
    }

    /// successor returns the session of shown that takes the place of id in order: the first after
    /// it, else the last before it; the first of order that shown holds when order lacks id.
    public static func successor(of id: String, in order: [String], among shown: Set<String>) -> String? {
        let kept = { (candidate: String) in candidate != id && shown.contains(candidate) }
        guard let index = order.firstIndex(of: id) else { return order.first(where: kept) }
        return order[(index + 1)...].first(where: kept) ?? order[..<index].last(where: kept)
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
