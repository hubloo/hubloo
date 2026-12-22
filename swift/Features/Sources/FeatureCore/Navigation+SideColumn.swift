/// SideColumn is what the last column of the window holds.
public enum SideColumn: Hashable, Sendable {
    /// The inspector of the session open.
    case inspector
    /// The small chat beside the page of the task of the given id.
    case taskChat(String)
}

/// The last column of the window: the inspector beside a session, the small chat beside the page of a
/// task. The button at the end of the header row and ⌥⌘I hide it and show it again, each of the two
/// keeping its own choice.
extension Navigation {
    /// sideColumn is what the last column holds for what the window shows, hidden or not; nil where
    /// the window has none: the new session, the board of a space, a page under a task. A new chat of a
    /// task keeps the one of its session to come, so that nothing moves as it takes over.
    public var sideColumn: SideColumn? {
        if tasks.isShown { return tasks.pageTaskID.map(SideColumn.taskChat) }
        return selectedSessionID == nil && newSessionTask == nil ? nil : .inspector
    }

    /// isSideColumnShown says the user keeps the last column shown, the one that goes with what the
    /// window shows.
    public var isSideColumnShown: Bool {
        tasks.isShown ? tasks.isChatShown : isInspectorShown
    }

    /// canToggleInspector says the window has a last column to hide or show.
    public var canToggleInspector: Bool { sideColumn != nil }
}
