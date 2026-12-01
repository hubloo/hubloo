import SwiftUI

/// The surfaces the components are laid on. None has a border: a card is a filled surface with a
/// very light shadow, and a nested content sits in a well of card color inside a grey surface.
public enum SurfaceStyle: Sendable {
    /// A card on the background of the window: the blocks of the inspector.
    case card
    /// A grey surface inside a card: a file card, a plan, the detail of a chip.
    case group
    /// The well of card color inside a group, inset by `Spacing.inset`.
    case well
}

/// The shadows of the app, from the faintest to the most lifted.
public enum ShadowStyle: Sendable {
    /// A card: barely there in the light appearance, none in the dark.
    case card
    /// A selected segment raised above its track.
    case raised
    /// A list floating over the conversation.
    case floating

    var radius: CGFloat {
        switch self {
        case .card, .raised: 1.5
        case .floating: 16
        }
    }

    var offset: CGFloat {
        switch self {
        case .card, .raised: 1
        case .floating: 6
        }
    }
}

extension View {
    /// Lays the view on one of the surfaces of the design system.
    public func surface(_ style: SurfaceStyle) -> some View {
        modifier(SurfaceModifier(style: style))
    }

    /// Outlines a card with the faint accent line of the active chat of a group of chats while
    /// isActive: a card is never framed otherwise.
    public func activeOutline(_ isActive: Bool) -> some View {
        modifier(ActiveOutlineModifier(isActive: isActive))
    }

    /// Gives the view one of the shadows of the design system.
    public func elevation(_ style: ShadowStyle) -> some View {
        modifier(ElevationModifier(style: style))
    }
}

private struct SurfaceModifier: ViewModifier {
    let style: SurfaceStyle
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        switch style {
        case .card:
            content
                .background(theme.surface, in: .rect(cornerRadius: Radius.card))
                .elevation(.card)
        case .group:
            content.background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.card))
        case .well:
            content.background(theme.surfaceWell, in: .rect(cornerRadius: Radius.well))
        }
    }
}

private struct ElevationModifier: ViewModifier {
    let style: ShadowStyle
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.shadow(color: style == .card ? theme.cardShadow : theme.shadow, radius: style.radius, y: style.offset)
    }
}

private struct ActiveOutlineModifier: ViewModifier {
    let isActive: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.overlay {
            if isActive {
                RoundedRectangle(cornerRadius: Radius.card)
                    .strokeBorder(theme.activeOutline, lineWidth: Size.activeOutline)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
