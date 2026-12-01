import DesignSystem
import FeatureCore
import SwiftUI

/// ChatDropOutcome is what a session dropped on a half of a chat does, which the zone of the drop
/// announces before the user lets go.
enum ChatDropOutcome: Equatable {
    /// The session takes its place in a group: forming it, joining it or moving within it.
    case place(ChatGroups.Placement)
    /// The window cannot hold one chat more, even widened as far as its screen allows.
    case noRoom

    /// of is what dropping the session dragged on side of the chat target does among groups, fits
    /// telling whether the screen holds that many chats side by side; nil when it does nothing.
    static func of(
        _ dragged: String, beside target: String, side: ChatGroups.Side, groups: ChatGroups, fits: (Int) -> Bool
    ) -> ChatDropOutcome? {
        let placement = groups.placement(of: dragged, beside: target, side: side)
        guard placement != .none else { return nil }
        return fits(groups.count(placing: dragged, beside: target)) ? .place(placement) : .noRoom
    }

    /// label says what the drop does.
    var label: String {
        switch self {
        case .place(.create): String(localized: "Create a group", bundle: #bundle)
        case .place(.add): String(localized: "Add to group", bundle: #bundle)
        case .place(.move), .place(.none): String(localized: "Move here", bundle: #bundle)
        case .noRoom: String(localized: "No room", bundle: #bundle)
        }
    }

    /// isRefused says the drop does nothing but tell why.
    var isRefused: Bool {
        self == .noRoom
    }

    /// side is the half of a chat width wide that a drag at location, from its left edge, hovers.
    static func side(at location: CGFloat, width: CGFloat) -> ChatGroups.Side {
        location < width / 2 ? .leading : .trailing
    }
}

/// ChatDrop lets a session dragged within the window land on the left or the right half of a chat:
/// the half it hovers shows what letting go does, forming a group with a chat alone, growing the
/// group of the chat, or moving a chat within it, and turns red where the window has no room for
/// one chat more. A drop places the session there as the active chat, the window keeping the row of
/// a group it joins where it stands in the sidebar (Navigation.lastPlaced); the window widens when
/// the chats need it.
struct ChatDrop: ViewModifier {
    let sessionID: String
    /// fits says the screen holds that many chats side by side.
    let fits: (Int) -> Bool
    @Environment(Navigation.self) private var navigation
    @State private var hovered: ChatGroups.Side?
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
            .onDrop(
                of: [SessionDrag.type],
                delegate: ChatDropDelegate(
                    sessionID: sessionID, navigation: navigation, fits: fits, width: width, hovered: $hovered)
            )
            .overlay(alignment: hovered == .leading ? .leading : .trailing) {
                if let hovered, let outcome = outcome(on: hovered) {
                    DropZone(outcome.label, isRefused: outcome.isRefused)
                        .frame(width: width / 2)
                }
            }
    }

    private func outcome(on side: ChatGroups.Side) -> ChatDropOutcome? {
        guard let dragged = navigation.draggedSessionID else { return nil }
        return ChatDropOutcome.of(dragged, beside: sessionID, side: side, groups: navigation.groups, fits: fits)
    }
}

/// ChatDropDelegate follows a drag over a chat: the half it hovers, and the drop.
@MainActor
private struct ChatDropDelegate: DropDelegate {
    let sessionID: String
    let navigation: Navigation
    let fits: (Int) -> Bool
    let width: CGFloat
    @Binding var hovered: ChatGroups.Side?

    func validateDrop(info: DropInfo) -> Bool {
        navigation.draggedSessionID != nil
    }

    func dropEntered(info: DropInfo) {
        hovered = ChatDropOutcome.side(at: info.location.x, width: width)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let side = ChatDropOutcome.side(at: info.location.x, width: width)
        if hovered != side { hovered = side }
        guard case .place = outcome(on: side) else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        hovered = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let side = ChatDropOutcome.side(at: info.location.x, width: width)
        hovered = nil
        guard let dragged = navigation.draggedSessionID, case .place = outcome(on: side) else { return false }
        navigation.draggedSessionID = nil
        navigation.place(dragged, beside: sessionID, side: side)
        return true
    }

    private func outcome(on side: ChatGroups.Side) -> ChatDropOutcome? {
        guard let dragged = navigation.draggedSessionID else { return nil }
        return ChatDropOutcome.of(dragged, beside: sessionID, side: side, groups: navigation.groups, fits: fits)
    }
}
