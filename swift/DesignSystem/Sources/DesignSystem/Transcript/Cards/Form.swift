import Foundation

/// FormCardContent is what a form card shows: a few fields the user fills in at once, each holding
/// the value it shows now, and what keeps a field from being sent once the user changed it.
public struct FormCardContent: Sendable, Hashable {
    /// Field is one field of a form: what it asks, the line under it, and its value.
    public struct Field: Sendable, Hashable, Identifiable {
        /// The name the answer gives its value by.
        public var id: String
        /// What the field asks, in a few words.
        public var label: String
        /// The grey line under the field, as the rule its value follows; nil for none.
        public var hint: String?
        /// Whether the form is sent only once the field holds a value: its grey line says so from
        /// the start, before its hint.
        public var isRequired: Bool
        /// The kind of value the field takes, with the value it holds.
        public var kind: FormFieldKind
        /// What the red line under the field says in place of its hint, nil for nothing.
        public var problem: FormProblem?

        public init(
            id: String, label: String, hint: String? = nil, isRequired: Bool = false, kind: FormFieldKind,
            problem: FormProblem? = nil
        ) {
            self.id = id
            self.label = label
            self.hint = hint
            self.isRequired = isRequired
            self.kind = kind
            self.problem = problem
        }
    }

    /// The most characters a text holds, as the service takes it.
    public static let maximumTextLength = 2000
    /// The largest number a number field holds, either way, as the service takes it.
    public static let largestNumber: Double = 1e15

    /// The fields, in the order they are shown.
    public var fields: [Field]
    /// Whether every field holds a value the form sends: the button that sends it is enabled then.
    public var canSend: Bool

    public init(fields: [Field], canSend: Bool = true) {
        self.fields = fields
        self.canSend = canSend
    }
}

/// FormFieldKind is the kind of value a field of a form takes, with the value it holds.
public enum FormFieldKind: Sendable, Hashable {
    /// A text, on one line or several, and the grey example it shows while empty.
    case text(String, placeholder: String? = nil, multiline: Bool = false)
    /// One of a few options; nil while none is chosen.
    case choice(String?, options: [String])
    /// On or off.
    case toggle(Bool)
    /// A number as the user types it, in the language of the reader, its bounds, and whether it
    /// is whole.
    case number(String, min: Double? = nil, max: Double? = nil, isWhole: Bool = false)
}

/// FormProblem is what keeps the value of a field from being sent.
public enum FormProblem: Sendable, Hashable {
    /// The field is required, and empty.
    case required
    /// The text of a number field is no number.
    case notANumber
    /// The number has a fraction, and the field takes a whole one.
    case notWhole
    /// The number is below the least the field takes.
    case below(Double)
    /// The number is above the most the field takes.
    case above(Double)
    /// The text is longer than a text holds.
    case tooLong

    /// What the red line under the field says, in the language of locale.
    public func message(locale: Locale) -> String {
        let resource: LocalizedStringResource =
            switch self {
            case .required: LocalizedStringResource("Fill this in.", table: "CardForm", bundle: #bundle)
            case .notANumber: LocalizedStringResource("Enter a number.", table: "CardForm", bundle: #bundle)
            case .notWhole: LocalizedStringResource("Enter a whole number.", table: "CardForm", bundle: #bundle)
            case .below(let least):
                LocalizedStringResource(
                    "Enter \(FormFieldKind.numberText(least, locale: locale)) or more.", table: "CardForm",
                    bundle: #bundle)
            case .above(let most):
                LocalizedStringResource(
                    "Enter \(FormFieldKind.numberText(most, locale: locale)) or less.", table: "CardForm",
                    bundle: #bundle)
            case .tooLong:
                LocalizedStringResource(
                    "Shorten it to \(FormCardContent.maximumTextLength.formatted(.number.locale(locale))) characters.",
                    table: "CardForm", bundle: #bundle)
            }
        return resource.string(in: locale)
    }
}

extension FormCardContent.Field {
    /// Whether the grey line under the field says it is required: a required field of a kind the
    /// user may leave empty, so a Send disabled from the start says why. A toggle always holds a
    /// value.
    var marksRequired: Bool {
        if case .toggle = kind { return false }
        return isRequired
    }

    /// The line under the field: what keeps its value from being sent, once the user changed it;
    /// else "Required" for a required field, before its hint, or its hint alone; nil for nothing.
    func note(locale: Locale) -> String? {
        if let problem { return problem.message(locale: locale) }
        guard marksRequired else { return hint }
        let resource =
            if let hint {
                LocalizedStringResource("Required · \(hint)", table: "CardForm", bundle: #bundle)
            } else {
                FormWords.required
            }
        return resource.string(in: locale)
    }

    /// What VoiceOver reads of the line under the field: what keeps its value from being sent, or
    /// "Required" and its hint as parts of a sentence.
    func spokenNote(locale: Locale) -> String? {
        if let problem { return problem.message(locale: locale) }
        let required = marksRequired ? FormWords.required.string(in: locale) : nil
        let spoken = AccessibilityText.sentence([required, hint])
        return spoken.isEmpty ? nil : spoken
    }
}

/// FormWords are the words of the form card that more than one place says.
enum FormWords {
    /// The grey line under a required field: "Required".
    static let required = LocalizedStringResource("Required", table: "CardForm", bundle: #bundle)
}

extension FormFieldKind {
    /// What keeps the value from being sent, nil when nothing does: a required value left empty, a
    /// text too long, a number that is none or out of its bounds. A number is read in the language
    /// of locale.
    public func problem(isRequired: Bool, locale: Locale) -> FormProblem? {
        switch self {
        case .text(let text, _, _):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return isRequired ? .required : nil }
            return trimmed.count > FormCardContent.maximumTextLength ? .tooLong : nil
        case .choice(let option, _):
            return option == nil && isRequired ? .required : nil
        case .toggle:
            return nil
        case .number(let text, let min, let max, let isWhole):
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return isRequired ? .required : nil }
            guard let number = Self.numberValue(text, locale: locale) else { return .notANumber }
            if isWhole, number.rounded(.towardZero) != number { return .notWhole }
            let least = min ?? -FormCardContent.largestNumber
            let most = max ?? FormCardContent.largestNumber
            if number < least { return .below(least) }
            if number > most { return .above(most) }
            return nil
        }
    }

    /// The number a text holds, written in the language of locale or with a point; nil for a text
    /// that holds none, or no finite one. The whole text is the number: the separators of thousands
    /// of locale are left out, spaces too where locale groups with a space, the decimal separator
    /// of locale reads as a point, and a text with anything else around its number holds none.
    public static func numberValue(_ text: String, locale: Locale) -> Double? {
        var written = text.trimmingCharacters(in: .whitespaces)
        if let grouping = locale.groupingSeparator, !grouping.isEmpty, grouping != "." {
            written = written.replacingOccurrences(of: grouping, with: "")
            if grouping.allSatisfy(\.isWhitespace) {
                written.removeAll(where: \.isWhitespace)
            }
        }
        if let decimal = locale.decimalSeparator, !decimal.isEmpty, decimal != "." {
            written = written.replacingOccurrences(of: decimal, with: ".")
        }
        return Double(written).flatMap { $0.isFinite ? $0 : nil }
    }

    /// A number as a field shows it, in the language of locale: no separator between its thousands,
    /// so the user edits it as they would type it.
    public static func numberText(_ number: Double, locale: Locale) -> String {
        number.formatted(.number.grouping(.never).locale(locale))
    }

    /// What the value reads as once sent, in the language of locale: the text, the option, "On"
    /// or "Off", the number; nil for a value left empty.
    func shown(locale: Locale) -> String? {
        switch self {
        case .text(let text, _, _):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .choice(let option, _):
            return option
        case .toggle(let isOn):
            let resource =
                isOn
                ? LocalizedStringResource("On", table: "CardForm", bundle: #bundle)
                : LocalizedStringResource("Off", table: "CardForm", bundle: #bundle)
            return resource.string(in: locale)
        case .number(let text, _, _, _):
            return Self.numberValue(text, locale: locale).map { Self.numberText($0, locale: locale) }
        }
    }
}

#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// The body of a form card while it waits: each field under the one before, its label in a
        /// grey column as wide as the widest, its control after it, and the hint of the field or
        /// what keeps it from being sent under the control. It is the poster of the view the card
        /// hosts (`FormCardView`), which stands on it piece for piece; both take their text from the
        /// reading size of the conversation, and the slot their height.
        public static func formBody(
            _ content: FormCardContent, width: CGFloat, readingSize: ReadingSize, locale: Locale
        ) -> RowLayout {
            let geometry = FormGeometry(content, width: width, readingSize: readingSize, locale: locale)
            let fonts = FormFonts(readingSize: readingSize)
            var result = RowLayout(width: width, height: geometry.height)
            for row in geometry.rows {
                result.items += row.posterItems(fonts: fonts, locale: locale)
            }
            result.accessibilityLabel = geometry.rows.map { $0.spokenText(locale: locale) }.joined(separator: "\n")
            return result
        }

        /// The body of a form card once its question is settled, which the reader opens: each field
        /// and its value as the Get Info of the Finder, those the user sent for an answered card,
        /// those the form proposed otherwise. A field left empty shows nothing.
        public static func formValues(_ content: FormCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            let rows = content.fields.compactMap { field in
                field.kind.shown(locale: locale).map { (field.label, $0, mono: false) }
            }
            return rows.isEmpty ? .empty(width: width) : CardBody.keyValues(rows, width: width)
        }

        /// The button of a form card while it waits, after its decline, the chrome's "Cancel"
        /// (`CardDecline.cancel(locale:)`), which declines at once: "Send", which the app words,
        /// disabled until every field holds a value the form sends, as canSend tells.
        public static func formButtons(canSend: Bool, locale: Locale) -> [CardFooterButton] {
            [
                CardFooterButton(
                    title: LocalizedStringResource("Send", table: "CardForm", bundle: #bundle).string(in: locale),
                    command: CardCommand.answer, style: .primary, isEnabled: canSend)
            ]
        }

        /// What a click on the poster of a waiting form does, as VoiceOver names it: "Fill in".
        public static func formActivateLabel(locale: Locale) -> String {
            LocalizedStringResource("Fill in", table: "CardForm", bundle: #bundle).string(in: locale)
        }

        /// What the line a sent form folds into says of its answer: "Sent".
        public static func formSummary(locale: Locale) -> String {
            LocalizedStringResource("Sent", table: "CardForm", bundle: #bundle).string(in: locale)
        }
    }
#endif
