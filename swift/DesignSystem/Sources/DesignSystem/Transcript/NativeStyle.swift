#if os(macOS)
    import AppKit
    import SwiftUI
    import Synchronization

    /// NativeColor is a color of the theme for what AppKit draws: the conversation, drawn without
    /// SwiftUI so it scrolls on the render server alone. Each resolves to its light or dark value as
    /// it is drawn, so a change of appearance redraws rather than lays out again.
    public enum NativeColor: Sendable, Hashable {
        case textPrimary
        case textSecondary
        case accentText
        case surface
        case surfaceSecondary
        case surfaceWell
        case fill
        case hoverFill
        /// The opaque grey of a quiet line, as the rail the events of a timeline stand on.
        case strongFill
        case userBubble
        case rule
        case separator
        case addition
        case removal
        case additionBackground
        case removalBackground
        case success
        case danger
        case accent
        case attention
        /// The fill of the button of the answer a card proposes, under a label in onAccent.
        case accentFill
        /// The fill of the button of an answer that cannot be undone, under a label in onAccent.
        case dangerFill
        /// A label laid on the accent or the danger fill.
        case onAccent
        /// The fill behind a selected text, the one the reader chose for the Mac.
        case selection
        /// The first series of a chart, blue. The four colors of the series go in their fixed
        /// order, never cycled: each pair of them stays apart for a reader blind to red or green,
        /// so a chart holds four series at most.
        case chartSeries1
        /// The second series of a chart, orange: the pair the first two make parts the most.
        case chartSeries2
        /// The third series of a chart, teal.
        case chartSeries3
        /// The fourth series of a chart, magenta. In the dark, it stays apart from the third only
        /// with a second sign, which a chart gives by the names of its series.
        case chartSeries4
        case syntax(SyntaxKind)

        /// The color, dynamic between the light and the dark appearance.
        public var nsColor: NSColor {
            if case .selection = self { return .selectedTextBackgroundColor }
            if let cached = Self.cache.withLock({ $0[self] }) { return cached }
            let swatch = self.swatch(in: .standard)
            let color = NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rgba = isDark ? swatch.dark : swatch.light
                return NSColor(srgbRed: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.opacity)
            }
            // The threads that lay out and draw rows ask at once: the first color kept is the one
            // every one of them takes, so the same color compares equal wherever it was asked.
            return Self.cache.withLock { cache in
                if let kept = cache[self] { return kept }
                cache[self] = color
                return color
            }
        }

        private static let cache = Mutex<[NativeColor: NSColor]>([:])

        // One case per color of the theme: the switch grows with the palette, and stays exhaustive.
        // swiftlint:disable:next cyclomatic_complexity
        func swatch(in palette: Palette) -> Swatch {
            switch self {
            case .textPrimary: palette.textPrimary
            case .textSecondary: palette.textSecondary
            case .accentText: palette.accentText
            case .surface: palette.surface
            case .surfaceSecondary: palette.surfaceSecondary
            case .surfaceWell: palette.surfaceWell
            case .fill: palette.fill
            case .hoverFill: palette.hoverFill
            case .strongFill: palette.strongFill
            case .userBubble: palette.userBubble
            case .rule: palette.rule
            case .separator: palette.separator
            case .addition: palette.addition
            case .removal: palette.removal
            case .additionBackground: palette.additionBackground
            case .removalBackground: palette.removalBackground
            case .success: palette.success
            case .danger: palette.danger
            case .accent: palette.accent
            case .attention: palette.attention
            case .accentFill: palette.accentFill
            case .dangerFill: palette.dangerFill
            case .onAccent: palette.onAccent
            case .selection: palette.highlight
            case .chartSeries1: palette.chartSeries1
            case .chartSeries2: palette.chartSeries2
            case .chartSeries3: palette.chartSeries3
            case .chartSeries4: palette.chartSeries4
            case .syntax(let kind): Self.syntax(kind, in: palette)
            }
        }

        private static func syntax(_ kind: SyntaxKind, in palette: Palette) -> Swatch {
            switch kind {
            case .keyword: palette.syntaxKeyword
            case .string: palette.syntaxString
            case .number: palette.syntaxNumber
            case .comment: palette.syntaxComment
            case .type: palette.syntaxType
            case .function: palette.syntaxFunction
            case .property: palette.syntaxProperty
            case .inserted: palette.addition
            case .deleted: palette.removal
            case .meta: palette.syntaxMeta
            }
        }

        /// The color of a tone of text.
        public init(_ tone: TextTone) {
            switch tone {
            case .primary: self = .textPrimary
            case .secondary: self = .textSecondary
            case .accent: self = .accentText
            case .onAccent, .inverse: self = .surface
            case .success, .addition: self = .addition
            case .attention: self = .attention
            case .danger, .removal: self = .removal
            case .merged: self = .accentText
            }
        }

        /// The color of the icon of a status.
        public init(_ status: ActivityStatus) {
            switch status {
            case .pending, .cancelled, .skipped, .taskPending: self = .textSecondary
            case .working, .taskActive: self = .accent
            case .unread: self = .attention
            case .done, .taskDone: self = .success
            case .failed: self = .danger
            }
        }
    }

    /// NativeFont gives the fonts of the text styles and the reading roles to what AppKit draws.
    public enum NativeFont {
        /// The font of a text style, in its weight or another.
        public static func style(_ style: TextStyle, weight: Font.Weight? = nil) -> NSFont {
            let resolved = nsWeight(weight ?? style.weight)
            if style == .mono { return .monospacedSystemFont(ofSize: style.size, weight: resolved) }
            return .systemFont(ofSize: style.size, weight: resolved)
        }

        /// The font of a text style whose digits all take the same width, as a clock that counts
        /// on writes them: its text does not shake as the digits turn.
        public static func digits(_ style: TextStyle, weight: Font.Weight? = nil) -> NSFont {
            .monospacedDigitSystemFont(ofSize: style.size, weight: nsWeight(weight ?? style.weight))
        }

        /// The font of a reading role at a reading size, in its weight or another.
        public static func reading(_ role: ReadingRole, at size: ReadingSize, weight: Font.Weight? = nil) -> NSFont {
            let points = role.size(at: size)
            let resolved = nsWeight(weight ?? role.weight)
            if case .code = role { return .monospacedSystemFont(ofSize: points, weight: resolved) }
            return .systemFont(ofSize: points, weight: resolved)
        }

        /// The monospaced font of code inside a text of the role: a point smaller, so its wider
        /// letters sit level with the text around them.
        public static func inlineCode(_ role: ReadingRole, at size: ReadingSize) -> NSFont {
            .monospacedSystemFont(ofSize: role.size(at: size) - 1, weight: nsWeight(role.weight))
        }

        static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
            switch weight {
            case .ultraLight: .ultraLight
            case .thin: .thin
            case .light: .light
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            default: .regular
            }
        }
    }
#endif
