import SwiftUI

/// The six text styles of the app. Every text uses one of them: no other font or size exists.
public enum TextStyle: CaseIterable, Sendable {
    /// Session and page titles.
    case title
    /// The titles a step under the name of the app, in the same header row: "Session" over the
    /// inspector, the title of the conversation.
    case sectionTitle
    /// Block titles, such as "Tasks" or "Git".
    case heading
    /// Running text, and the chat.
    case text
    /// Secondary information: times, branches, paths.
    case subtitle
    /// Code, branches and commands.
    case mono

    /// The point size of the style at the zoom of the app.
    public var size: CGFloat {
        size(at: .current)
    }

    /// The point size of the style at a zoom, in whole points.
    public func size(at zoom: Zoom) -> CGFloat {
        zoom.textPoints(baseSize)
    }

    /// The point size of the style at the actual size.
    var baseSize: CGFloat {
        switch self {
        case .title: 22
        case .sectionTitle: 17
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
        case .sectionTitle, .heading: .semibold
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

/// The size the reader chose for the conversation. It scales the messages alone: their text, their
/// code and the headings of their Markdown, from the sizes of the text styles. The zoom scales the
/// result, as it scales every text.
public enum ReadingSize: Sendable, CaseIterable {
    case small
    case medium
    case large

    /// The points added to every size of a message.
    var step: CGFloat {
        switch self {
        case .small: -1
        case .medium: 0
        case .large: 2
        }
    }
}

/// The roles of the text of a message, each sized by the reading size.
public enum ReadingRole: Sendable, Hashable {
    /// Running text, as the text style.
    case text
    /// Code, as the mono style.
    case code
    /// A heading of Markdown, from 1, the largest, to 6.
    case heading(Int)

    /// The point size of the role at the given reading size and zoom: the reading size picks the
    /// size at the actual size, which the zoom scales.
    public func size(at reading: ReadingSize, zoom: Zoom = .current) -> CGFloat {
        let base =
            switch self {
            case .text: TextStyle.text.baseSize
            case .code: TextStyle.mono.baseSize
            case .heading(let level): TextStyle.text.baseSize + Self.headingSteps[min(max(level, 1), 6) - 1]
            }
        return zoom.textPoints(base + reading.step)
    }

    /// The weight of the role.
    public var weight: Font.Weight {
        switch self {
        case .text, .code: .regular
        case .heading(let level): level <= 2 ? .bold : .semibold
        }
    }

    /// The font of the role at the given reading size.
    public func font(at reading: ReadingSize) -> Font {
        switch self {
        case .code: .system(size: size(at: reading), weight: weight, design: .monospaced)
        default: .system(size: size(at: reading), weight: weight)
        }
    }

    /// The font of the code inside a text of the role: monospaced, a point smaller, so its wider
    /// letters sit level with the text around them.
    public func inlineCodeFont(at reading: ReadingSize) -> Font {
        .system(size: size(at: reading) - 1, weight: weight, design: .monospaced)
    }

    /// How much larger than the text each level of heading is.
    private static let headingSteps: [CGFloat] = [7, 4, 2, 0, 0, 0]
}

extension EnvironmentValues {
    /// The size the conversation below is read at.
    @Entry public var readingSize: ReadingSize = .medium
}

extension View {
    /// Sets the font of a role of a message at the reading size of the environment, with a tone of
    /// the theme.
    public func readingStyle(_ role: ReadingRole, tone: TextTone = .primary, weight: Font.Weight? = nil) -> some View {
        modifier(ReadingStyleModifier(role: role, tone: tone, weight: weight))
    }
}

private struct ReadingStyleModifier: ViewModifier {
    let role: ReadingRole
    let tone: TextTone
    let weight: Font.Weight?
    @Environment(\.theme) private var theme
    @Environment(\.readingSize) private var readingSize

    func body(content: Content) -> some View {
        content
            .font(role.font(at: readingSize).weight(weight ?? role.weight))
            .foregroundStyle(tone.color(in: theme))
    }
}
