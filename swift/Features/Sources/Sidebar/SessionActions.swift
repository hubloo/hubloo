import DesignSystem
import FeatureCore
import Foundation
import Kit

/// SessionAction is a command the swipe and the right-click menu of a session send.
public enum SessionAction: String, CaseIterable, Sendable, Identifiable {
    case markRead
    case archive

    public var id: String { rawValue }

    /// title is the label of the action in the menu.
    public var title: String {
        switch self {
        case .markRead: "Marquer comme lu"
        case .archive: "Archiver"
        }
    }

    /// symbol is the symbol of the action.
    public var symbol: Symbol {
        switch self {
        case .markRead: .markRead
        case .archive: .archive
        }
    }

    /// available are the actions that apply to session, in the order of the menu.
    public static func available(for session: Hubloo_V1_Session) -> [SessionAction] {
        session.unread ? [.markRead, .archive] : [.archive]
    }

    /// perform sends the command of the action on sessionID through store. The store changes only
    /// once the service reflects it. An archived session leaves the manual order of settings, so if it
    /// comes back, relaunched, it comes on top as a new one.
    @MainActor
    public func perform(on sessionID: String, in store: Store, settings: SettingsModel) async throws {
        switch self {
        case .markRead:
            try await store.markRead(sessionID)
        case .archive:
            try await store.archive(sessionID)
            try settings.update { $0.order.sessions.removeAll { $0 == sessionID } }
        }
    }
}
