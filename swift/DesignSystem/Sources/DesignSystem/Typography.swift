import SwiftUI

/// The five text styles of the app. Every text uses one of them: no other font or size exists.
public enum TextStyle: CaseIterable, Sendable {
    /// Session and page titles.
    case title
    /// Block titles, such as "Tasks" or "Git".
    case heading
    /// Running text, and the chat.
    case text
    /// Secondary information: times, branches, paths.
    case subtitle
    /// Code, branches and commands.
    case mono

    /// The point size of the style.
    public var size: CGFloat {
        switch self {
        case .title: 22
        case .heading: 12
        case .text: 13
        case .subtitle: 11
        case .mono: 11
        }
    }

    /// The weight of the style.
    public var weight: Font.Weight {
        switch self {
        case .title: .bold
        case .heading: .semibold
        case .text, .subtitle, .mono: .regular
        }
    }

    /// The font of the style.
    public var font: Font {
        switch self {
        case .mono: .system(size: size, weight: weight, design: .monospaced)
        default: .system(size: size, weight: weight)
        }
    }
}

/// The role of the color of a text, read from the theme.
public enum TextTone: Sendable {
    /// The main text.
    case primary
    /// The grey, secondary text.
    case secondary
    /// The accent, in the darker blue of text.
    case accent
    /// Text laid on the accent fill.
    case onAccent
    /// Text on the inverse fill of a primary button.
    case inverse
    /// Success, in the darker green of text.
    case success
    /// Attention, in the darker orange of text.
    case attention
    /// Danger, in the darker red of text.
    case danger
    /// The added lines of a diff.
    case addition
    /// The removed lines of a diff.
    case removal
    /// Merged, in the purple of text.
    case merged

    func color(in theme: Theme) -> Color {
        switch self {
        case .primary: theme.textPrimary
        case .secondary: theme.textSecondary
        case .accent: theme.accentText
        case .onAccent: theme.onAccent
        case .inverse: theme.surface
        case .success, .addition: theme.addition
        case .attention: theme.attentionText
        case .danger, .removal: theme.removal
        case .merged: theme.mergedText
        }
    }
}

extension View {
    /// Sets the font of the given text style, with the color of its role in the theme.
    public func textStyle(_ style: TextStyle) -> some View {
        modifier(TextStyleModifier(style: style, tone: nil, weight: nil))
    }

    /// Sets the font of the given text style with another tone, and optionally another weight of
    /// the same size: a grey value beside a title, a title emphasized while unread.
    public func textStyle(_ style: TextStyle, tone: TextTone, weight: Font.Weight? = nil) -> some View {
        modifier(TextStyleModifier(style: style, tone: tone, weight: weight))
    }
}

private struct TextStyleModifier: ViewModifier {
    let style: TextStyle
    let tone: TextTone?
    let weight: Font.Weight?
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .font(style.font.weight(weight ?? style.weight))
            .monospacedDigit()
            .foregroundStyle((tone ?? (style == .subtitle ? .secondary : .primary)).color(in: theme))
    }
}
