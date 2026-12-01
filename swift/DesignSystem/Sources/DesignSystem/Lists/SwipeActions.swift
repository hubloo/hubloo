import SwiftUI

/// TableListAction is an action a swipe on a row of a TableList reveals, as a round button holding
/// its symbol alone: its title is its tooltip and what VoiceOver says.
public struct TableListAction: Identifiable {
    /// The identity of the action.
    public let id: String
    let title: String
    let symbol: Symbol
    let tint: Color
    let isDestructive: Bool
    let perform: @MainActor () -> Void

    /// TableListAction shows symbol on the tint of the theme given, titled title, and runs perform.
    /// A destructive action is never the one against the edge of the row.
    public init(
        id: String, title: String, symbol: Symbol, tint: Color, isDestructive: Bool = false,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.isDestructive = isDestructive
        self.perform = perform
    }

    /// swipeOrder lays actions out from the edge of the row, the first against it: the actions
    /// that undo nothing go last, the furthest from the fingers.
    static func swipeOrder(_ actions: [TableListAction]) -> [TableListAction] {
        actions.filter { !$0.isDestructive } + actions.filter(\.isDestructive)
    }
}

/// SwipeLayout places the actions a swipe reveals on a row of a TableList: round buttons side by
/// side against the trailing edge, the one a swipe reaches first against the edge. It is pure, so
/// its tests read it without a table.
enum SwipeLayout {
    /// The side of a round button.
    static var diameter: CGFloat { Size.swipeAction }
    /// The space between two buttons.
    static var spacing: CGFloat { Spacing.xs }
    /// The space between the buttons and the edges of the strip.
    static var padding: CGFloat { Spacing.s }

    /// width is the width of a strip of count buttons, zero without any.
    static func width(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * diameter + CGFloat(count - 1) * spacing + 2 * padding
    }

    /// stripOrder is actions as the strip lays them out from its leading side: the reverse of their
    /// order from the edge, so the destructive ones, last from the edge, come first, the furthest
    /// from it.
    static func stripOrder(_ actions: [TableListAction]) -> [TableListAction] {
        TableListAction.swipeOrder(actions).reversed()
    }

    /// offset is where the content of a row stands once the pointer moved it by translation from
    /// start, toward the leading edge only, and a little past the strip of width at most.
    static func offset(from start: CGFloat, by translation: CGFloat, width: CGFloat) -> CGFloat {
        min(0, max(-width * 1.25, start + translation))
    }

    /// isOpen tells whether a swipe that ends with the content at offset leaves the strip of width
    /// open: once past half of it.
    static func isOpen(at offset: CGFloat, width: CGFloat) -> Bool {
        width > 0 && offset < -width / 2
    }
}

/// SwipeActionButton is an action a swipe reveals: a round button holding its symbol alone, on the
/// tint of the action, its title kept for VoiceOver and the tooltip.
struct SwipeActionButton: View {
    let action: TableListAction
    let onPerform: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            onPerform()
            action.perform()
        } label: {
            Image(action.symbol)
                .iconSize(.medium)
                .foregroundStyle(theme.onAccent)
                .frame(width: SwipeLayout.diameter, height: SwipeLayout.diameter)
                .background(action.tint, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(action.title)
        .accessibilityLabel(action.title)
    }
}

/// SwipeActionStrip is the strip of the round buttons a swipe reveals, centered on the height of
/// its row.
struct SwipeActionStrip: View {
    let actions: [TableListAction]
    let onPerform: () -> Void

    var body: some View {
        HStack(spacing: SwipeLayout.spacing) {
            ForEach(SwipeLayout.stripOrder(actions)) { action in
                SwipeActionButton(action: action, onPerform: onPerform)
            }
        }
        .padding(.horizontal, SwipeLayout.padding)
        .frame(maxHeight: .infinity)
    }
}

/// The samples of the previews, in English as they are: a title and a symbol, by id.
private let previewActions: [(id: String, sample: (String, Symbol))] = [
    ("read", ("Mark as read", .markRead)), ("archive", ("Archive", .archive)), ("delete", ("Delete", .trash)),
]

private struct SwipeActionStripPreview: View {
    @Environment(\.theme) private var theme

    var body: some View {
        SwipeActionStrip(
            actions: previewActions.map { sample in
                let isDestructive = sample.id == "delete"
                return TableListAction(
                    id: sample.id, title: sample.sample.0, symbol: sample.sample.1,
                    tint: isDestructive ? theme.danger : theme.actionNeutral, isDestructive: isDestructive
                ) {}
            }, onPerform: {}
        )
        .frame(height: Size.swipeAction * 2)
    }
}

#Preview("Light") { SwipeActionStripPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SwipeActionStripPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
