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

    /// selection is what the centre shows.
    public var selection: Selection
    /// sidebarMode is the view of the sidebar.
    public var sidebarMode: SidebarMode
    /// openProject is the key of the project whose sessions the Projets view shows, nil for the list
    /// of the projects.
    public var openProject: String?
    /// visibleSessionIDs are the sessions the sidebar lists, in their order, for ⌘↑ and ⌘↓.
    public var visibleSessionIDs: [String] = []
    /// isWindowActive says the window is the key window of the active app; the window keeps it up to
    /// date.
    public var isWindowActive = false
    /// searchFocusRequest goes up each time ⌘K asks the search field for the focus.
    public private(set) var searchFocusRequest = 0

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
