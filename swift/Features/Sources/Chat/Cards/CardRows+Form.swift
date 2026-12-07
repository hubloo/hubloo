import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `ask_form` (`FormCard`), mapped onto the design system: a few fields the user fills
/// in at once, drawn as a poster until the reader activates them, then edited in the view the card
/// hosts over it. While it waits, the chrome's "Cancel" declines at once and the app's "Send" sends
/// the values. Each value the user gives comes back as a command, `card/form/value/<field>/<value>`,
/// which keeps it in the state of the row by the id of its field; Send reads them there, and a
/// field the user never changed sends the value the form proposed. Return, in a field of one line
/// or once the reader clicked the card, sends them as Send does, when Send is enabled. Answered, its
/// line says "Sent", and opened it shows the values sent.
extension CardRows {
    /// The commands that keep the value of a field start with it, followed by the id of the field,
    /// a slash and the value.
    static let formValuePrefix = "card/form/value/"

    /// The form card laid out at width, in the state the reader left it in.
    static func form(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let content = formContent(entry, state: state, locale: locale)
        let isWaiting = entry.card.state == .waiting
        return ConversationLayouts.card(
            header: header(entry, default: .form),
            state: displayState(
                entry, summary: ConversationLayouts.formSummary(locale: locale), locale: locale,
                decline: .cancel(locale: locale)),
            isOpen: state.isOpen, isSending: state.isSending,
            buttons: ConversationLayouts.formButtons(canSend: content.canSend, locale: locale),
            actions: actionButtons(entry), width: width, locale: locale
        ) { inner in
            guard isWaiting else { return ConversationLayouts.formValues(content, width: inner, locale: locale) }
            let poster = ConversationLayouts.formBody(
                content, width: inner, readingSize: context.readingSize, locale: locale)
            return CardBody.slot(
                entryID: entry.id, height: poster.height, poster: poster, isActive: state.isActive,
                activateLabel: ConversationLayouts.formActivateLabel(locale: locale), width: inner)
        }
    }

    /// The fields of a form as the design system draws them: while the card waits, each holds the
    /// value the user gave, or the one the form proposes, and says what keeps a value the user gave
    /// from being sent; answered, each holds the value sent. A field of a kind this app does not
    /// know, as a newer service may send, is left out.
    static func formContent(_ entry: CardEntry, state: CardRowState, locale: Locale) -> FormCardContent {
        let isWaiting = entry.card.state == .waiting
        let sent: [String: Hubloo_V1_FormValue]? =
            if case .form(let answer) = entry.card.answer.answer {
                Dictionary(answer.values.map { ($0.fieldID, $0) }, uniquingKeysWith: { first, _ in first })
            } else {
                nil
            }
        let fields: [FormCardContent.Field] = entry.card.form.fields.compactMap { field in
            guard var kind = formKind(field, locale: locale) else { return nil }
            var problem: FormProblem?
            if !isWaiting, let sent {
                kind = kind.sent(sent[field.fieldID], locale: locale)
            } else if isWaiting, let value = state.element[formKey(field.fieldID)] {
                kind = kind.holding(value)
                problem = kind.problem(isRequired: field.required, locale: locale)
            }
            return FormCardContent.Field(
                id: field.fieldID, label: field.label, hint: field.hint.isEmpty ? nil : field.hint,
                isRequired: field.required, kind: kind, problem: problem)
        }
        let canSend = fields.allSatisfy { $0.kind.problem(isRequired: $0.isRequired, locale: locale) == nil }
        return FormCardContent(fields: fields, canSend: canSend)
    }

    /// The kind of a field holding the value the form proposes, a number written in the language of
    /// locale; nil for a kind this app does not know.
    static func formKind(_ field: Hubloo_V1_FormField, locale: Locale) -> FormFieldKind? {
        switch field.kind {
        case .text(let text):
            return .text(
                text.defaultValue, placeholder: text.placeholder.isEmpty ? nil : text.placeholder,
                multiline: text.multiline)
        case .choice(let choice):
            let proposed = choice.options.contains(choice.defaultValue) ? choice.defaultValue : nil
            return .choice(proposed, options: choice.options)
        case .toggle(let toggle):
            return .toggle(toggle.defaultValue)
        case .number(let number):
            return .number(
                number.hasDefaultValue ? FormFieldKind.numberText(number.defaultValue, locale: locale) : "",
                min: number.hasMin ? number.min : nil, max: number.hasMax ? number.max : nil,
                isWhole: number.integer)
        case nil:
            return nil
        }
    }

    /// The view the form card hosts in its slot while it waits: its fields, which keep each value
    /// the user gives through `performForm`, and send the form on Return in a field of one line. It
    /// is keyed by the fields of the card, so a card replaced under its key never shows the values
    /// of the one before.
    @MainActor
    static func formView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        guard entry.card.state == .waiting else { return nil }
        let content = formContent(entry, state: state, locale: .current)
        return AnyView(
            FormCardView(
                content,
                onChange: { fieldID, kind in
                    let command = formValuePrefix + fieldID + "/" + kind.heldValue
                    Task { await context.perform(command) }
                },
                onSubmit: { Task { await context.perform(CardKey.return) } }
            )
            .id(entry.card.form))
    }

    /// The answer the form card sends: the value of each field that holds one, nil while a value
    /// keeps the form from being sent.
    static func formAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        let locale = Locale.current
        let content = formContent(entry, state: state, locale: locale)
        guard content.canSend else { return nil }
        let values: [Hubloo_V1_FormValue] = content.fields.compactMap { field in
            guard var value = field.kind.answer(locale: locale) else { return nil }
            value.fieldID = field.id
            return value
        }
        return .with { $0.form = .with { $0.values = values } }
    }

    /// Runs a command of the form card: `card/form/value/<field>/<value>` keeps the value the user
    /// gave a field of the waiting card, and Return sends the values as Send does, when Send is
    /// enabled.
    @MainActor
    static func performForm(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard entry.card.state == .waiting else { return false }
        if command == CardKey.return {
            guard let answer = formAnswer(for: entry, state: state, context: context) else { return false }
            await context.answer(answer)
            return false
        }
        guard command.hasPrefix(formValuePrefix) else { return false }
        let rest = command.dropFirst(formValuePrefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return false }
        let fieldID = String(rest[..<slash])
        guard entry.card.form.fields.contains(where: { $0.fieldID == fieldID }) else { return false }
        state.element[formKey(fieldID)] = String(rest[rest.index(after: slash)...])
        return true
    }

    /// The key of the state of the row that holds the value the user gave the field fieldID.
    static func formKey(_ fieldID: String) -> String { "value/" + fieldID }
}

extension FormFieldKind {
    /// The value the kind holds, as the state of a row keeps it: the text, the option, "1" or "0".
    fileprivate var heldValue: String {
        switch self {
        case .text(let text, _, _): text
        case .number(let text, _, _, _): text
        case .choice(let option, _): option ?? ""
        case .toggle(let isOn): isOn ? "1" : "0"
        }
    }

    /// The kind holding value, as the state of a row keeps it; an option the field does not offer
    /// chooses none.
    fileprivate func holding(_ value: String) -> FormFieldKind {
        switch self {
        case .text(_, let placeholder, let multiline): .text(value, placeholder: placeholder, multiline: multiline)
        case .number(_, let min, let max, let isWhole): .number(value, min: min, max: max, isWhole: isWhole)
        case .choice(_, let options): .choice(options.contains(value) ? value : nil, options: options)
        case .toggle: .toggle(value == "1")
        }
    }

    /// The kind holding the value sent, a field sent empty holding nothing.
    fileprivate func sent(_ value: Hubloo_V1_FormValue?, locale: Locale) -> FormFieldKind {
        switch (self, value?.value) {
        case (.text(_, let placeholder, let multiline), .text(let text)?):
            .text(text, placeholder: placeholder, multiline: multiline)
        case (.choice(_, let options), .choice(let option)?): .choice(option, options: options)
        case (.toggle, .toggle(let isOn)?): .toggle(isOn)
        case (.number(_, let min, let max, let isWhole), .number(let number)?):
            .number(Self.numberText(number, locale: locale), min: min, max: max, isWhole: isWhole)
        default: holding("")
        }
    }

    /// The value the kind sends, without the id of its field; nil for a value left empty.
    fileprivate func answer(locale: Locale) -> Hubloo_V1_FormValue? {
        switch self {
        case .text(let text, _, _):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .with { $0.text = trimmed }
        case .choice(let option, _):
            return option.map { option in .with { $0.choice = option } }
        case .toggle(let isOn):
            return .with { $0.toggle = isOn }
        case .number(let text, _, _, _):
            return Self.numberValue(text, locale: locale).map { number in .with { $0.number = number } }
        }
    }
}
