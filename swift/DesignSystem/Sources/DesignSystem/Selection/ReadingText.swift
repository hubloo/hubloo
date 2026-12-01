#if os(macOS)
    import AppKit
    import SwiftUI

    /// ReadingText turns the attributed text of a message, as Markdown parsed it, into the text
    /// TextKit draws: the fonts of its reading role, its emphasis, its inline code and its links.
    enum ReadingText {
        /// The attribute marking inline code, whose fill the text view draws with a margin.
        static let inlineCode = NSAttributedString.Key("hubloo.inlineCode")
        /// The attribute of a link, apart from the one of AppKit, which TextKit would underline.
        static let link = NSAttributedString.Key("hubloo.link")
        /// The room on each side of inline code, as much as its fill leaves above its letters.
        static let codeMargin = Spacing.xxxs

        /// How a text is drawn: its role at the reading size, and the colors of the theme.
        struct Style: Equatable {
            var role: ReadingRole
            var readingSize: ReadingSize
            var weight: Font.Weight?
            var color: NSColor
            var linkColor: NSColor
            var alignment: NSTextAlignment = .natural
        }

        /// The text drawn of content in style.
        static func attributed(_ content: AttributedString, style: Style) -> NSAttributedString {
            let size = style.role.size(at: style.readingSize)
            let weight = nsWeight(style.weight ?? style.role.weight)
            let base = font(role: style.role, size: size, weight: weight)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = Spacing.xxxs
            paragraph.alignment = style.alignment
            let result = NSMutableAttributedString()
            for run in content.runs {
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: base, .foregroundColor: style.color, .paragraphStyle: paragraph,
                ]
                let intent = run.inlinePresentationIntent ?? []
                if intent.contains(.code) {
                    attributes[.font] = NSFont.monospacedSystemFont(
                        ofSize: style.role.size(at: style.readingSize) - 1, weight: nsWeight(style.role.weight))
                    attributes[inlineCode] = true
                } else if intent.contains(.stronglyEmphasized) || intent.contains(.emphasized) {
                    attributes[.font] = emphasized(
                        base, role: style.role, size: size, isStrong: intent.contains(.stronglyEmphasized),
                        isItalic: intent.contains(.emphasized))
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let color = run.swiftUI.foregroundColor {
                    attributes[.foregroundColor] = NSColor(color)
                }
                if let link = run.link {
                    attributes[Self.link] = link
                    attributes[.foregroundColor] = style.linkColor
                }
                result.append(NSAttributedString(string: String(content[run.range].characters), attributes: attributes))
            }
            keepRoomAroundCode(in: result)
            return result
        }

        /// Widens the letter before each inline code and its last letter, so its fill has room on
        /// both sides.
        private static func keepRoomAroundCode(in text: NSMutableAttributedString) {
            text.enumerateAttribute(inlineCode, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard value != nil, range.length > 0 else { return }
                if range.location > 0 {
                    text.addAttribute(.kern, value: codeMargin, range: NSRange(location: range.location - 1, length: 1))
                }
                text.addAttribute(.kern, value: codeMargin, range: NSRange(location: NSMaxRange(range) - 1, length: 1))
            }
        }

        private static func font(role: ReadingRole, size: CGFloat, weight: NSFont.Weight) -> NSFont {
            if case .code = role { return .monospacedSystemFont(ofSize: size, weight: weight) }
            return .systemFont(ofSize: size, weight: weight)
        }

        private static func emphasized(
            _ base: NSFont, role: ReadingRole, size: CGFloat, isStrong: Bool, isItalic: Bool
        ) -> NSFont {
            var font = isStrong ? self.font(role: role, size: size, weight: .bold) : base
            if isItalic {
                let descriptor = font.fontDescriptor.withSymbolicTraits(
                    font.fontDescriptor.symbolicTraits.union(.italic))
                font = NSFont(descriptor: descriptor, size: size) ?? font
            }
            return font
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
