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
        case .rewind: "Revenir ici"
        case .edit: "Modifier et renvoyer"
        case .fork: "Repartir d'ici"
        case .copy: "Copier"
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
    let actions: [UserMessageAction]
    let onAction: ((UserMessageAction) -> Void)?
    private var match: BubbleMatch?
    @State private var isHovered = false

    /// The bubble of the given message, with the icons of actions; without an action handler, no
    /// icons are shown.
    public init(
        _ text: String, actions: [UserMessageAction] = UserMessageAction.allCases,
        onAction: ((UserMessageAction) -> Void)? = nil
    ) {
        self.text = text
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
            HStack(spacing: 0) {
                Spacer(minLength: Size.bubbleIndent)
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
        content
            .padding(.vertical, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .background(theme.userBubble, in: BubbleShape())
    }
}

extension BubbleText {
    /// The text; on the Mac it selects with the messages around it, as one document.
    @ViewBuilder fileprivate var content: some View {
        #if os(macOS)
            SelectableText(
                content: ReadingText.attributed(
                    AttributedString(text),
                    style: ReadingText.Style(
                        role: .text, readingSize: .medium, weight: nil, color: NSColor(theme.textPrimary),
                        linkColor: NSColor(theme.accentText))),
                wraps: true, selectionColor: .selectedTextBackgroundColor, codeFill: .clear)
        #else
            Text(text).textStyle(.text).textSelection(.enabled)
        #endif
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
        UserBubble("Passe l'auth des routes en middleware et ajoute les tests") { _ in }
        UserBubble("Super. Ajoute aussi un rate limit sur /login")
    }
    .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    VStack(spacing: Spacing.m) {
        UserBubble("Passe l'auth des routes en middleware et ajoute les tests") { _ in }
        UserBubble("Super. Ajoute aussi un rate limit sur /login")
    }
    .previewSurface(.dark, width: Size.chat)
}
