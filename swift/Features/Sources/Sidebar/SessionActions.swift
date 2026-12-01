import DesignSystem
import FeatureCore
import Foundation
import Kit

/// SessionAction is a command the swipe and the right-click menu of a session send.
public enum SessionAction: String, CaseIterable, Sendable, Identifiable {
    case markRead
    case complete
    case duplicate
    case archive
    case delete

    public var id: String { rawValue }

    /// title is the label of the action in the menu.
    public var title: String {
        switch self {
        case .markRead: String(localized: "Mark as Read", bundle: #bundle)
        case .complete: String(localized: "Mark as Finished", bundle: #bundle)
        case .duplicate: String(localized: "Duplicate", bundle: #bundle)
        case .archive: String(localized: "Archive", bundle: #bundle)
        case .delete: String(localized: "Delete", bundle: #bundle)
        }
    }

    /// symbol is the symbol of the action.
    public var symbol: Symbol {
        switch self {
        case .markRead: .markRead
        case .complete: .done
        case .duplicate: .duplicate
        case .archive: .archive
        case .delete: .trash
        }
    }

    /// isDestructive tells an action that cannot be undone: the list asks before it sends it.
    public var isDestructive: Bool { self == .delete }

    /// confirmation is the question the list asks before it sends the action, nil for an action it
    /// sends at once: one that can be undone, as an archive, is never asked.
    public var confirmation: Confirmation? {
        switch self {
        case .delete:
            Confirmation(
                String(localized: "Delete this session?", bundle: #bundle),
                message: String(localized: "The conversation will be permanently deleted.", bundle: #bundle),
                action: title, isDestructive: true)
        case .markRead, .complete, .duplicate, .archive:
            nil
        }
    }

    /// available are the actions that apply to session, in the order of the menu.
    public static func available(for session: Hubloo_V1_Session) -> [SessionAction] {
        allCases.filter { action in
            switch action {
            case .markRead: session.unread
            case .complete: session.state != .done
            case .duplicate, .archive, .delete: true
            }
        }
    }

    /// swiped are the actions a swipe shows, in the order of the menu: the others stay in the menu,
    /// so the buttons fit the width of the sidebar.
    public static func swiped(for session: Hubloo_V1_Session) -> [SessionAction] {
        available(for: session).filter { [.markRead, .archive, .delete].contains($0) }
    }

    /// perform sends the command of the action on sessionID through store. The store changes only
    /// once the service reflects it: a deleted session leaves, a duplicate appears with its event, and
    /// the ManualOrderKeeper drops an archived session from the manual order.
    @MainActor
    public func perform(on sessionID: String, in store: Store) async throws {
        switch self {
        case .markRead: try await store.markRead(sessionID)
        case .complete: try await store.complete(sessionID)
        case .duplicate: _ = try await store.duplicate(sessionID)
        case .archive: try await store.archive(sessionID)
        case .delete: try await store.delete(sessionID)
        }
    }
}

/// GroupAction is a command on a group of chats the sidebar offers: none stops an agent, each
/// session going on alone.
public enum GroupAction: String, Sendable, Identifiable {
    /// ungroup dissolves the group: its sessions go on alone.
    case ungroup
    /// leave takes a session out of its group.
    case leave

    public var id: String { rawValue }

    /// title is the label of the action in the menu.
    public var title: String {
        switch self {
        case .ungroup: String(localized: "Ungroup", bundle: #bundle)
        case .leave: String(localized: "Remove from Group", bundle: #bundle)
        }
    }

    /// symbol is the symbol of the action.
    public var symbol: Symbol {
        switch self {
        case .ungroup: .ungroup
        case .leave: .leaveGroup
        }
    }
}
