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
