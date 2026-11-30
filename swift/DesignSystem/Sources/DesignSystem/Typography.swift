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
        case .heading: 12.5
        case .text: 13
        case .subtitle: 11
        case .mono: 11.5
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

extension View {
    /// Sets the font of the given text style, with the color of its role in the theme.
    public func textStyle(_ style: TextStyle) -> some View {
        modifier(TextStyleModifier(style: style))
    }
}

private struct TextStyleModifier: ViewModifier {
    let style: TextStyle
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .font(style.font)
            .foregroundStyle(style == .subtitle ? theme.textSecondary : theme.textPrimary)
    }
}
