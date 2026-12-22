import SwiftUI

/// What can be done with a message the user sent, from the icons under its bubble.
public enum UserMessageAction: CaseIterable, Sendable, Hashable {
    /// Go back to this message.
    case rewind
    /// Edit the message and send it again.
    case edit
    /// Start a new session from this message.
    case fork
    /// Copy the message.
    case copy

    /// The name of the action, shown under the pointer.
    public var title: String {
        switch self {
        case .rewind: String(localized: "Go back here", bundle: #bundle)
        case .edit: String(localized: "Edit and resend", bundle: #bundle)
        case .fork: String(localized: "Fork from here", bundle: #bundle)
        case .copy: String(localized: "Copy", bundle: #bundle)
        }
    }

    var symbol: Symbol {
        switch self {
        case .rewind: .rewind
        case .edit: .edit
        case .fork: .fork
        case .copy: .copy
        }
    }
}

/// A message of the user: a grey bubble on the right. Under the pointer, the icons of its actions
/// appear below it, in a space kept for them so the conversation never jumps.
public struct UserBubble: View {
    let text: String
    let span: BubbleSpan
    let actions: [UserMessageAction]
    let onAction: ((UserMessageAction) -> Void)?
    private var match: BubbleMatch?
    @State private var isHovered = false

    /// The bubble of the given message, as wide as span lets it, with the icons of actions; without an
    /// action handler, no icons are shown.
    public init(
        _ text: String, span: BubbleSpan = .share, actions: [UserMessageAction] = UserMessageAction.allCases,
        onAction: ((UserMessageAction) -> Void)? = nil
    ) {
        self.text = text
        self.span = span
        self.actions = actions
        self.onAction = onAction
    }

    /// matchedGeometry ties the bubble itself, not the row it sits in, to the view of id in
    /// namespace, so a message can move into its bubble from where it was written.
    public func matchedGeometry(id: some Hashable, in namespace: Namespace.ID) -> UserBubble {
        var bubble = self
        bubble.match = BubbleMatch(id: AnyHashable(id), namespace: namespace)
        return bubble
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: Spacing.xxs) {
            BubbleRow(span: span) {
                if let match {
                    BubbleText(text: text)
                        .matchedGeometryEffect(id: match.id, in: match.namespace)
                } else {
                    BubbleText(text: text)
                }
            }
            // VoiceOver offers the actions on the message itself, the icons showing under the
            // pointer only.
            .accessibilityElement(children: .combine)
            .accessibilityActions {
                if let onAction {
                    ForEach(actions, id: \.self) { action in
                        Button(action.title) { onAction(action) }
                    }
                }
            }
            if let onAction {
                HStack(spacing: Spacing.xxxs) {
                    ForEach(actions, id: \.self) { action in
                        PlainIconButton(action.symbol, help: action.title, size: .small) {
                            onAction(action)
                        }
                    }
                }
                .opacity(isHovered ? 1 : 0)
                .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
    }
}

/// BubbleMatch is the identity a bubble shares with another view of its namespace.
private struct BubbleMatch {
    let id: AnyHashable
    let namespace: Namespace.ID
}

/// The grey bubble itself, its tail at the bottom right.
struct BubbleText: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .textStyle(.text)
            .textSelection(.enabled)
            .padding(.vertical, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .background(theme.userBubble, in: BubbleShape())
    }
}

/// BubbleRow takes the whole width it is offered and lays its bubble on the right, at the width the
/// bubble needs, never wider than `Size.bubble(in:span:)` of that width: as the conversation lays out
/// the bubble of a message. Offered no bound, it is as wide as its bubble.
struct BubbleRow: Layout {
    var span = BubbleSpan.share

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let bubble = subviews.first else { return .zero }
        let widest = proposal.width.map { Size.bubble(in: $0, span: span) }
        let size = bubble.sizeThatFits(ProposedViewSize(width: widest, height: nil))
        guard let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        let size = bubble.sizeThatFits(
            ProposedViewSize(width: Size.bubble(in: bounds.width, span: span), height: nil))
        bubble.place(
            at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: ProposedViewSize(size))
    }
}

/// The rounded shape of a bubble, its bottom right corner tighter: the side it was sent from.
struct BubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(
            topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.card, bottomTrailingRadius: Radius.tight,
            topTrailingRadius: Radius.card, style: .continuous
        )
        .path(in: rect)
    }
}

#Preview("Light") {
    VStack(spacing: Spacing.m) {
        UserBubble("Move the route auth into a middleware and add the tests") { _ in }
        UserBubble("Great. Add a rate limit on /login too")
    }
    .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    VStack(spacing: Spacing.m) {
        UserBubble("Move the route auth into a middleware and add the tests") { _ in }
        UserBubble("Great. Add a rate limit on /login too")
    }
    .previewSurface(.dark, width: Size.chat)
}
