import DesignSystem
import FeatureCore

/// CenterPage is what the centre of the window shows, as far as going from one to another goes.
enum CenterPage: Hashable {
    case tasks
    case newSession
    /// A chat alone, by its session, or the chats of a group, by the group.
    case chats(String)

    /// shown is what navigation shows.
    @MainActor static func shown(by navigation: Navigation) -> CenterPage {
        if navigation.tasks.isShown { return .tasks }
        return (navigation.shownGroup?.id ?? navigation.selectedSessionID).map(CenterPage.chats) ?? .newSession
    }

    /// slide is the way a chat comes in: back from the tasks, which stand after the chats, and from another
    /// chat along the list of the sidebar. The chat of a first message shows under it at once. The pages
    /// that are no chat come in on their own.
    @MainActor static func slide(from old: CenterPage, to new: CenterPage, in navigation: Navigation) -> PageSlide? {
        guard case .chats(let id) = new else { return nil }
        switch old {
        case .tasks: return .backward
        case .newSession: return navigation.newSessionHandsOver ? nil : .forward
        case .chats(let former):
            let listed = navigation.visibleSessionIDs
            func place(_ id: String) -> Int? {
                let group = navigation.groups.group(id: id)
                return listed.firstIndex { $0 == id || group?.contains($0) == true }
            }
            guard let before = place(former), let after = place(id) else { return .forward }
            return after < before ? .backward : .forward
        }
    }
}
