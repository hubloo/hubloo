import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `ask_choice` (`ChoiceCard`), mapped onto the design system: its options, their
/// previews as they arrive, and, while it waits, the chrome's "Dismiss", which declines at once. A
/// click on an option of a card of one, or the key of its number, answers it; on a card of several
/// it checks the option, which "Send" or Return sends. A card that takes an answer in the words of
/// the user hosts its field in its slot once its line is clicked; what is written is kept in its
/// state, and Return or "Send" sends it. Answered, its line says the labels picked and what was
/// written.
extension CardRows {
    /// The key of the options checked in `CardRowState.element`, their positions joined by commas.
    static let choicePickedKey = "picked"
    /// The key of what the user wrote in the field of the card in `CardRowState.element`.
    static let choiceOtherKey = "other"

    /// The choice card laid out at width, in the state the reader left it in.
    static func choice(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let card = entry.card
        guard !card.choice.options.isEmpty else {
            return fallback(entry, state: state, width: width, locale: locale, decline: .dismiss(locale: locale))
        }
        let content = choiceContent(entry, state: state, context: context, width: width)
        let buttons =
            card.state == .waiting
            ? ConversationLayouts.choiceButtons(
                content, canSend: choiceAnswer(for: entry, state: state, context: context) != nil, locale: locale)
            : []
        return ConversationLayouts.card(
            header: header(entry, default: .choice),
            state: displayState(
                entry, summary: ConversationLayouts.choiceSummary(content, locale: locale), locale: locale,
                decline: .dismiss(locale: locale)),
            isOpen: state.isOpen, isSending: state.isSending, buttons: buttons, actions: actionButtons(entry),
            width: width,
            locale: locale
        ) { ConversationLayouts.choiceBody(content, width: $0, locale: locale) }
    }

    /// The options of a choice card as the design system draws them, at width: their previews as
    /// far as they are fetched, the options checked while it waits or picked once answered, and
    /// the answer in the words of the user it takes or was given.
    static func choiceContent(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat
    ) -> ChoiceCardContent {
        let card = entry.card
        let choice = card.choice
        let pixels = ConversationLayouts.choicePreviewPixels(options: choice.options.count, cardWidth: width)
        let options = choice.options.map { option in
            ChoiceCardContent.Option(
                label: option.label, detail: option.detail.isEmpty ? nil : option.detail,
                recommended: option.recommended,
                preview: option.previewAssetID.isEmpty
                    ? nil : choicePreview(option.previewAssetID, context: context, pixels: pixels))
        }
        let isWaiting = card.state == .waiting
        var picked: Set<Int> = []
        var other = ChoiceOther.none
        if isWaiting {
            if choice.multiple { picked = choicePicked(state, count: options.count) }
            if choice.allowOther { other = .field(entryID: entry.id, isActive: state.isActive) }
        } else if card.state == .answered, case .choice(let answer) = card.answer.answer {
            picked = Set(answer.picked.map(Int.init).filter(options.indices.contains))
            let written = answer.other.trimmingCharacters(in: .whitespacesAndNewlines)
            if !written.isEmpty { other = .written(written) }
        }
        return ChoiceCardContent(
            options: options, multiple: choice.multiple, other: other, picked: picked, isWaiting: isWaiting)
    }

    /// The preview of an option as far as its asset is fetched: missing once its fetch failed or its
    /// bytes never decode, a faint box until its image is decoded, which it asks for at the size it
    /// is drawn from the start, so it decodes as it arrives.
    static func choicePreview(_ assetID: String, context: CardContext, pixels: Int) -> ChoicePreview {
        if context.assets.failed.contains(assetID) || context.assets.undecodable.contains(assetID) { return .missing }
        return context.assets.image(assetID, maxPixelSize: pixels).map(ChoicePreview.image) ?? .loading
    }

    /// The positions of the options checked on a card of count options, as its state keeps them.
    static func choicePicked(_ state: CardRowState, count: Int) -> Set<Int> {
        let kept = state.element[choicePickedKey]?.split(separator: ",").compactMap { Int($0) } ?? []
        return Set(kept.filter { (0..<count).contains($0) })
    }

    /// The view the choice card hosts in its slot: the field of the answer in the words of the user,
    /// once its line is clicked, while the card waits. Each change is kept in the state of the card,
    /// which "Send" reads; Return sends, as "Send" does.
    @MainActor
    static func choiceView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        guard entry.card.state == .waiting, entry.card.choice.allowOther, state.isActive else { return nil }
        return AnyView(
            ChoiceOtherField(
                text: state.element[choiceOtherKey] ?? "",
                onChange: { written in Task { await context.perform(choiceOtherCommand(written)) } },
                onSubmit: { written in
                    Task {
                        await context.perform(choiceOtherCommand(written))
                        await context.perform(CardCommand.answer)
                    }
                }))
    }

    /// The answer "Send" sends: the options checked on a card of several, and what the user wrote
    /// in the field of a card that takes it; nil when there is neither.
    static func choiceAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        choiceAnswer(
            entry.card.choice, picked: choicePicked(state, count: entry.card.choice.options.count).sorted(),
            other: state.element[choiceOtherKey] ?? "")
    }

    /// The answer of options picked and of what was written, trimmed; nil when there is neither.
    static func choiceAnswer(_ choice: Hubloo_V1_ChoiceCard, picked: [Int], other: String) -> Hubloo_V1_CardAnswer? {
        let other = choice.allowOther ? other.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let picked = choice.multiple ? picked : []
        guard !picked.isEmpty || !other.isEmpty else { return nil }
        return .with {
            $0.choice = .with {
                $0.picked = picked.map { Int32($0) }
                $0.other = other
            }
        }
    }

    /// The command the field of the card runs as the user writes in it: what is written follows
    /// its prefix whole.
    static func choiceOtherCommand(_ written: String) -> String {
        choiceOtherPrefix + written
    }

    /// Runs a command of the choice card: a click on an option, or the key of its number, which
    /// answers a card of one at once, and checks or unchecks the option of a card of several;
    /// Return, which sends what is checked and written; and what the field writes, kept in its state.
    @MainActor
    static func performChoice(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let choice = entry.card.choice
        guard entry.card.state == .waiting else { return false }
        if command.hasPrefix(choiceOtherPrefix) {
            guard choice.allowOther else { return false }
            state.element[choiceOtherKey] = String(command.dropFirst(choiceOtherPrefix.count))
            return true
        }
        if command == CardKey.return {
            guard let answer = choiceAnswer(for: entry, state: state, context: context) else { return false }
            await context.answer(answer)
            return false
        }
        guard let index = choiceKeyedOption(command) ?? ChoiceCardContent.option(of: command),
            choice.options.indices.contains(index)
        else { return false }
        guard choice.multiple else {
            await context.answer(.with { $0.choice = .with { $0.picked = [Int32(index)] } })
            return false
        }
        let picked = choicePicked(state, count: choice.options.count).symmetricDifference([index])
        state.element[choicePickedKey] = picked.sorted().map(String.init).joined(separator: ",")
        return true
    }

    /// The commands the field of the card runs start with it.
    private static let choiceOtherPrefix = "card/choice/other/"

    /// The position of the option the digit of a key picks, counted from 0 as the key from 1; nil for
    /// another command.
    private static func choiceKeyedOption(_ command: String) -> Int? {
        (1...9).first { CardKey.digit($0) == command }.map { $0 - 1 }
    }
}
