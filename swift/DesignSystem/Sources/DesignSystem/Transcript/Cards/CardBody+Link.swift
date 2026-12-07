#if os(macOS)
    import AppKit

    extension CardBody {
        /// A link a card shows, as text in style: its label in the color of the links of a message,
        /// opening url, when url is one a link of the agent may open (`SafeLink`); otherwise its
        /// label alone, in color, which opens nothing. The chrome and every element draw the links
        /// of a card through it, so no card opens a file, a shell or another app.
        public static func link(
            _ label: String, url: URL, style: TextStyle, color: NativeColor = .textPrimary
        ) -> NSAttributedString {
            guard SafeLink.allows(url) else { return NativeText.label(label, style: style, color: color) }
            let text = NSMutableAttributedString(
                attributedString: NativeText.label(label, style: style, color: .accentText))
            text.addAttribute(.link, value: url, range: NSRange(location: 0, length: text.length))
            return text
        }
    }
#endif
