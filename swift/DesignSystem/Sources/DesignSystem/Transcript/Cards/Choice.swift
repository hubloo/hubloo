import Foundation

#if os(macOS)
    import AppKit
    import SwiftUI
#endif

/// ChoiceCardContent is what a choice card shows: the options of a question the agent asks, which
/// the user picks from, and, once answered, what they picked and wrote. The options are answers the
/// user gives, never the button that approves an action: their labels are the agent's.
public struct ChoiceCardContent: Sendable, Hashable {
    /// Option is one option of a choice card.
    public struct Option: Sendable, Hashable {
        /// The answer, in a few words.
        public var label: String
        /// What picking it means; nil for nothing.
        public var detail: String?
        /// Whether the agent recommends it, which the card says after its label.
        public var recommended: Bool
        /// The image that shows the option, nil for none: the options of a card with previews stand
        /// side by side, each under its image.
        public var preview: ChoicePreview?

        public init(label: String, detail: String? = nil, recommended: Bool = false, preview: ChoicePreview? = nil) {
            self.label = label
            self.detail = detail
            self.recommended = recommended
            self.preview = preview
        }
    }

    /// The options, in the order they are numbered, from 1.
    public var options: [Option]
    /// Whether the user picks several options, each with its box, then sends them; one only, at
    /// once, when false.
    public var multiple: Bool
    /// The answer the user writes in their own words, where the card takes one.
    public var other: ChoiceOther
    /// The positions of the options picked: those checked while a card of several waits, those
    /// answered once it is.
    public var picked: Set<Int>
    /// Whether the card waits on the user: its options then take clicks.
    public var isWaiting: Bool

    public init(
        options: [Option], multiple: Bool = false, other: ChoiceOther = .none, picked: Set<Int> = [],
        isWaiting: Bool = true
    ) {
        self.options = options
        self.multiple = multiple
        self.other = other
        self.picked = picked
        self.isWaiting = isWaiting
    }

    /// The prefix of the commands that pick an option, which the element of the chat runs.
    static let pickPrefix = "card/choice/pick/"

    /// The command a click on the option at index runs: it answers a card of one option, and
    /// checks or unchecks the option of a card of several.
    public static func pickCommand(_ index: Int) -> String {
        "\(pickPrefix)\(index)"
    }

    /// The position of the option a command picks; nil for another command.
    public static func option(of command: String) -> Int? {
        guard command.hasPrefix(pickPrefix) else { return nil }
        return Int(command.dropFirst(pickPrefix.count)).flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// ChoiceOther is the answer of a choice card in the words of the user.
public enum ChoiceOther: Sendable, Hashable {
    /// The card takes none.
    case none
    /// The card takes one: a line the reader clicks, then, once active, the field SwiftUI draws in
    /// the slot of the card of the entry entryID (`ChoiceOtherField`).
    case field(entryID: String, isActive: Bool)
    /// What the user wrote, once the card is answered.
    case written(String)
}

/// ChoicePreview is the image of an option of a choice card, as far as it is fetched.
public enum ChoicePreview: Sendable, Hashable {
    /// The image is on its way: a faint box stands in its place.
    case loading
    /// The image could not be fetched or read: the box shows the symbol of a photo.
    case missing
    #if os(macOS)
        /// The image, decoded at the size it is drawn.
        case image(RowImage)
    #endif

    public static func == (lhs: ChoicePreview, rhs: ChoicePreview) -> Bool {
        switch (lhs, rhs) {
        case (.loading, .loading), (.missing, .missing): true
        #if os(macOS)
            case (.image(let left), .image(let right)): left === right
        #endif
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .loading: hasher.combine(0)
        case .missing: hasher.combine(1)
        #if os(macOS)
            case .image(let image): hasher.combine(ObjectIdentifier(image))
        #endif
        }
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of a choice card: its options one under the other, each its number, or the box
        /// of a card of several, in the column of the icons, then its label, "Recommended" in grey
        /// after the one the agent recommends, and its detail in grey. Options with previews stand
        /// side by side instead, each under its image. While the card waits, a click on an option
        /// runs `ChoiceCardContent.pickCommand`, its row lit under the pointer, and the line "Other
        /// answer…" of a card that takes one opens the field of its slot. Once answered, the card
        /// opened marks what was picked and shows what was written. VoiceOver reads an option a
        /// sentence: its number, its label, whether it is recommended and checked, its detail.
        public static func choiceBody(_ content: ChoiceCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result = ChoiceLayout(content, width: width, locale: locale).layout()
            result.accessibilityLabel = choiceSpokenText(content, locale: locale)
            return result
        }

        /// The buttons of the footer of a choice card that waits, after the chrome's "Dismiss":
        /// "Send", the app's word, for a card of several or once its field is open, which sends what
        /// is checked and written and stays grey until canSend. A card of one option answers as an
        /// option is clicked, and has none.
        public static func choiceButtons(
            _ content: ChoiceCardContent, canSend: Bool, locale: Locale
        ) -> [CardFooterButton] {
            var sends = content.multiple
            if case .field(_, true) = content.other { sends = true }
            guard sends else { return [] }
            return [
                CardFooterButton(
                    title: LocalizedStringResource("Send", table: "CardChoice", bundle: #bundle).string(in: locale),
                    command: CardCommand.answer, style: .primary, isEnabled: canSend)
            ]
        }

        /// What the line an answered choice card folds into says of its answer: the labels of the
        /// options picked, in their order, then what the user wrote, as a list of the language of
        /// the reader ("Lint and Tests").
        public static func choiceSummary(_ content: ChoiceCardContent, locale: Locale) -> String {
            var parts = content.options.indices.filter(content.picked.contains).map { content.options[$0].label }
            if case .written(let text) = content.other { parts.append(text) }
            return parts.formatted(.list(type: .and).locale(locale))
        }

        /// The longest side, in pixels, the previews of a card of count options laid out at
        /// cardWidth are decoded at: twice the box each is drawn in.
        public static func choicePreviewPixels(options count: Int, cardWidth: CGFloat) -> Int {
            let box = ChoiceGrid(count: count, width: cardBodyWidth(cardWidth)).columnWidth
            return Int((box * 2).rounded(.up))
        }

        /// What VoiceOver says of the body of a choice card, in place of its texts: a sentence per
        /// option, then the answer written, one a line.
        private static func choiceSpokenText(_ content: ChoiceCardContent, locale: Locale) -> String {
            let words = ChoiceWords(locale: locale)
            var lines = content.options.enumerated().map { index, option in
                AccessibilityText.sentence([
                    "\(index + 1)", option.label, option.recommended ? words.recommended : nil,
                    words.state(of: index, in: content), option.trimmedDetail,
                ])
            }
            switch content.other {
            case .none: break
            case .field: lines.append(words.otherLine)
            case .written(let text): lines.append(AccessibilityText.sentence([words.other, text]))
            }
            return lines.joined(separator: "\n")
        }
    }

    /// ChoiceOtherField is the field of a choice card the user writes an answer of their own in,
    /// which the chat hosts in the slot of the card once its line "Other answer…" is clicked: it
    /// takes the focus, says each change, and Return sends. It paints the surface of the card under
    /// itself, as a body of a slot does. Its text is that of the options, which the reading size
    /// leaves as it is, so its slot keeps the height of the line.
    public struct ChoiceOtherField: View {
        private let onChange: @MainActor (String) -> Void
        private let onSubmit: @MainActor (String) -> Void
        @State private var text: String
        @FocusState private var isFocused: Bool
        @Environment(\.theme) private var theme

        /// The field holding text, which tells onChange what the user writes and onSubmit what
        /// they send.
        public init(
            text: String, onChange: @escaping @MainActor (String) -> Void,
            onSubmit: @escaping @MainActor (String) -> Void
        ) {
            _text = State(initialValue: text)
            self.onChange = onChange
            self.onSubmit = onSubmit
        }

        public var body: some View {
            TextField(LocalizedStringResource("Other answer", table: "CardChoice", bundle: #bundle), text: $text)
                .textFieldStyle(.plain)
                .textStyle(.text)
                .focused($isFocused)
                .onChange(of: text) { _, written in onChange(written) }
                .onSubmit { onSubmit(text) }
                .onAppear { isFocused = true }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(theme.surfaceSecondary)
        }
    }

    extension ChoiceCardContent.Option {
        /// The detail without the blanks around it, nil when nothing is left.
        var trimmedDetail: String? {
            guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
                return nil
            }
            return detail
        }
    }

    /// ChoiceWords holds what a choice card writes in the language of its reader.
    struct ChoiceWords {
        let recommended: String
        let otherLine: String
        let other: String
        let checked: String
        let unchecked: String
        let chosen: String

        init(locale: Locale) {
            recommended = LocalizedStringResource("Recommended", table: "CardChoice", bundle: #bundle)
                .string(in: locale)
            otherLine = LocalizedStringResource("Other answer…", table: "CardChoice", bundle: #bundle)
                .string(in: locale)
            other = LocalizedStringResource("Other answer", table: "CardChoice", bundle: #bundle).string(in: locale)
            checked = LocalizedStringResource("checked", table: "CardChoice", bundle: #bundle).string(in: locale)
            unchecked = LocalizedStringResource("unchecked", table: "CardChoice", bundle: #bundle).string(in: locale)
            chosen = LocalizedStringResource("chosen", table: "CardChoice", bundle: #bundle).string(in: locale)
        }

        /// What VoiceOver says of whether the option at index is picked: checked or not on a card
        /// of several that waits, chosen once answered, nothing otherwise.
        func state(of index: Int, in content: ChoiceCardContent) -> String? {
            let isPicked = content.picked.contains(index)
            guard content.isWaiting else { return isPicked ? chosen : nil }
            guard content.multiple else { return nil }
            return isPicked ? checked : unchecked
        }
    }

    /// ChoiceGrid is how the options of a card with previews stand side by side: as many columns as
    /// the width holds of them, two at most when four would not fit, one under the other past that.
    struct ChoiceGrid {
        let columns: Int
        let columnWidth: CGFloat
        let gap: CGFloat

        /// The narrowest a column of a preview grows before the options wrap.
        static var minimumColumn: CGFloat { Spacing.xl * 6 }

        init(count: Int, width: CGFloat) {
            gap = Spacing.m
            let count = max(count, 1)
            let fitting = max(Int((width + gap) / (Self.minimumColumn + gap)), 1)
            columns = count <= fitting ? count : min(fitting, 2)
            columnWidth = max((width - gap * CGFloat(columns - 1)) / CGFloat(columns), 1)
        }
    }
#endif
