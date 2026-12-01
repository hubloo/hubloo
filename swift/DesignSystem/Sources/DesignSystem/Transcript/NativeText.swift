#if os(macOS)
    import AppKit
    import SwiftUI

    /// NativeText builds the attributed texts AppKit draws in the conversation: the inline Markdown
    /// of a message at its reading size, code in its colors, and the plain labels of the rows.
    public enum NativeText {
        /// The attribute marking inline code, whose fill the row draws behind it.
        public static let inlineCode = NSAttributedString.Key("hubloo.inlineCode")

        /// How a text of a message is set.
        public struct Style: Sendable, Hashable {
            public var role: ReadingRole
            public var readingSize: ReadingSize
            public var weight: Font.Weight?
            public var color: NativeColor
            public var alignment: NSTextAlignment

            public init(
                role: ReadingRole, readingSize: ReadingSize, weight: Font.Weight? = nil,
                color: NativeColor = .textPrimary,
                alignment: NSTextAlignment = .natural
            ) {
                self.role = role
                self.readingSize = readingSize
                self.weight = weight
                self.color = color
                self.alignment = alignment
            }
        }

        /// The gap between the lines of a message, as SwiftUI sets it in the bubbles and the code.
        static var lineSpacing: CGFloat { Spacing.xxxs }

        /// The text of inline Markdown, its emphasis, code, strikethrough and links set.
        public static func reading(_ content: AttributedString, style: Style) -> NSAttributedString {
            let base = NativeFont.reading(style.role, at: style.readingSize, weight: style.weight)
            let paragraph = paragraphStyle(alignment: style.alignment)
            let result = NSMutableAttributedString()
            for run in content.runs {
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: base, .foregroundColor: style.color.nsColor, .paragraphStyle: paragraph,
                ]
                let intent = run.inlinePresentationIntent ?? []
                if intent.contains(.code) {
                    attributes[.font] = NativeFont.inlineCode(style.role, at: style.readingSize)
                    attributes[inlineCode] = true
                    attributes[.backgroundColor] = NativeColor.fill.nsColor
                } else if intent.contains(.stronglyEmphasized) || intent.contains(.emphasized) {
                    attributes[.font] = emphasized(
                        style, isStrong: intent.contains(.stronglyEmphasized), isItalic: intent.contains(.emphasized))
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link = run.link {
                    attributes[.link] = link
                    attributes[.foregroundColor] = NativeColor.accentText.nsColor
                }
                result.append(NSAttributedString(string: String(content[run.range].characters), attributes: attributes))
            }
            return result
        }

        /// Code in the colors of its kinds, at the reading size.
        public static func code(_ code: String, spans: [SyntaxSpan], readingSize: ReadingSize) -> NSAttributedString {
            let result = NSMutableAttributedString(
                string: code,
                attributes: [
                    .font: NativeFont.reading(.code, at: readingSize),
                    .foregroundColor: NativeColor.textPrimary.nsColor,
                    .paragraphStyle: paragraphStyle(alignment: .natural),
                ])
            // The runs count scalars, the attributed string UTF-16 units.
            var utf16 = 0
            var scalar = 0
            var scalars = code.unicodeScalars.makeIterator()
            let count = result.length
            for span in spans {
                while scalar < span.range.lowerBound, let next = scalars.next() {
                    utf16 += next.utf16.count
                    scalar += 1
                }
                let start = utf16
                while scalar < span.range.upperBound, let next = scalars.next() {
                    utf16 += next.utf16.count
                    scalar += 1
                }
                guard start < count else { break }
                result.addAttribute(
                    .foregroundColor, value: NativeColor.syntax(span.kind).nsColor,
                    range: NSRange(location: start, length: min(utf16, count) - start))
            }
            return result
        }

        /// A plain label in a text style.
        public static func label(
            _ string: String, style: TextStyle, color: NativeColor = .textPrimary, weight: Font.Weight? = nil
        ) -> NSAttributedString {
            NSAttributedString(
                string: string,
                attributes: [.font: NativeFont.style(style, weight: weight), .foregroundColor: color.nsColor])
        }

        /// Plain text at a reading size, with the gap between its lines.
        public static func plain(_ string: String, style: Style) -> NSAttributedString {
            NSAttributedString(
                string: string,
                attributes: [
                    .font: NativeFont.reading(style.role, at: style.readingSize, weight: style.weight),
                    .foregroundColor: style.color.nsColor, .paragraphStyle: paragraphStyle(alignment: style.alignment),
                ])
        }

        private static func paragraphStyle(alignment: NSTextAlignment) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = lineSpacing
            paragraph.alignment = alignment
            return paragraph
        }

        private static func emphasized(_ style: Style, isStrong: Bool, isItalic: Bool) -> NSFont {
            var font = NativeFont.reading(style.role, at: style.readingSize, weight: isStrong ? .bold : style.weight)
            if isItalic {
                let descriptor = font.fontDescriptor.withSymbolicTraits(
                    font.fontDescriptor.symbolicTraits.union(.italic))
                font = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
            }
            return font
        }
    }
#endif
