import DesignSystem
import FeatureCore
import SwiftUI

/// SidebarHint is what an empty view of the sidebar says, and the shortcut that fills it.
public struct SidebarHint: Equatable, Sendable {
    public let message: String
    public let symbol: Symbol
    public let shortcut: String?

    /// hint is the line of the view mode while it lists nothing. In the search, query is the text of
    /// the field and failed says the last query reached no machine, which the field already shows
    /// with its own icon; an empty field says nothing, its placeholder inviting to type.
    public static func hint(for mode: SidebarMode, query: String = "", failed: Bool = false) -> SidebarHint? {
        switch mode {
        case .inProgress:
            SidebarHint(
                message: String(localized: "No session in progress — start a new one", bundle: #bundle),
                symbol: .inProgress,
                shortcut: AppShortcut.newSession.label)
        case .folders:
            SidebarHint(
                message: String(localized: "No folder — start a session in one", bundle: #bundle),
                symbol: .folder,
                shortcut: AppShortcut.newSession.label)
        case .recents:
            SidebarHint(
                message: String(localized: "No recent session — start a new one", bundle: #bundle), symbol: .clock,
                shortcut: AppShortcut.newSession.label)
        case .search:
            searchHint(query: query, failed: failed)
        }
    }

    /// emptyFolder is the line of a folder of the list without a session in progress.
    public static var emptyFolder: SidebarHint {
        SidebarHint(
            message: String(localized: "No session in this folder — start a new one", bundle: #bundle),
            symbol: .folder, shortcut: AppShortcut.newSession.label)
    }

    private static func searchHint(query: String, failed: Bool) -> SidebarHint? {
        if failed || query.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        return SidebarHint(message: String(localized: "No results", bundle: #bundle), symbol: .search, shortcut: nil)
    }
}

extension SidebarHint {
    /// view is the hint drawn by the design system.
    @MainActor var view: EmptyListHint {
        EmptyListHint(message, symbol: symbol, shortcut: shortcut)
    }
}

/// SidebarSlide is the way the view of the sidebar slides when the switcher changes it, like the
/// pages of a paged control: toward the leading edge when the new view is further right in the
/// switcher, toward the trailing edge when it is further left.
public enum SidebarSlide: Equatable, Sendable {
    /// forward goes to a view further right: the new one comes in from the trailing edge.
    case forward
    /// backward goes to a view further left: the new one comes in from the leading edge.
    case backward

    /// between is the slide from the view old to the view new, by their places in the switcher.
    public static func between(_ old: SidebarMode, _ new: SidebarMode) -> SidebarSlide {
        let modes = SidebarMode.allCases
        let oldIndex = modes.firstIndex(of: old) ?? 0
        let newIndex = modes.firstIndex(of: new) ?? 0
        return newIndex < oldIndex ? .backward : .forward
    }

    /// insertion is the edge the new view comes in from.
    public var insertion: Edge {
        self == .forward ? .trailing : .leading
    }

    /// removal is the edge the old view leaves by.
    public var removal: Edge {
        self == .forward ? .leading : .trailing
    }

    /// pushed moves a level of a view that drills in, the Folders view and its sessions: the level
    /// this slide goes to comes in from its insertion edge, and leaves by the same edge when the
    /// slide is undone. Going into a folder slides forward, back to the list slides backward.
    var pushed: AnyTransition {
        .move(edge: insertion).combined(with: .opacity)
    }
}
