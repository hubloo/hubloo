import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `code_tour` (`CodeTourCard`), mapped onto the design system: the step the reader is
/// on, its code read when the card was shown, or the list of the steps. Its header says which step
/// it is and goes to the step before or after, or shows the list; a click on a line of the list
/// goes to its step. The step and the list are the state of the chat (`CardRowState.element`),
/// never of the card. It hosts no view and sends no answer.
extension CardRows {
    /// The keys of what the code tour card keeps in `CardRowState.element`: the index of the step
    /// the reader is on, and whether the list of the steps shows.
    enum CodeTourState {
        static let step = "step"
        static let steps = "steps"
        static let shown = "shown"
    }

    /// The code tour card laid out at width, in the state the reader left it in.
    static func codeTour(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = codeTourContent(entry.card.codeTour, state: state) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        let header = header(
            entry, default: .codeTour, tag: ConversationLayouts.codeTourTag(content, locale: locale),
            trailing: ConversationLayouts.codeTourButtons(content, locale: locale))
        return ConversationLayouts.card(
            header: header, state: displayState(entry, locale: locale), isOpen: state.isOpen,
            footer: actionsFooter(entry), width: width, locale: locale
        ) { ConversationLayouts.codeTourBody(content, width: $0, locale: locale) }
    }

    /// The steps of a code tour as the design system draws them, on the step the reader left it
    /// on; nil for a tour without a step, which draws its fallback.
    static func codeTourContent(_ tour: Hubloo_V1_CodeTourCard, state: CardRowState) -> CodeTourCardContent? {
        guard !tour.steps.isEmpty else { return nil }
        let steps = tour.steps.map { step in
            CodeTourCardContent.Step(
                title: step.title, path: step.path, startLine: Int(step.startLine),
                endLine: Int(max(step.endLine, step.startLine)), note: step.note, lines: step.lines,
                firstLine: Int(max(step.firstLine, 1)))
        }
        return CodeTourCardContent(
            steps: steps, current: codeTourStep(state), showsSteps: state.element[CodeTourState.steps] != nil)
    }

    /// The index of the step the reader is on, the first until they move.
    static func codeTourStep(_ state: CardRowState) -> Int {
        state.element[CodeTourState.step].flatMap(Int.init) ?? 0
    }

    /// The view the code tour card hosts in its slot: none.
    @MainActor
    static func codeTourView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the code tour card sends: none.
    static func codeTourAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the code tour card: goes to the next step or the one before, round the
    /// tour, shows or hides the list of the steps, or goes to a step of the list, which closes it.
    /// Returns whether the state changed.
    @MainActor
    static func performCodeTour(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let count = entry.card.codeTour.steps.count
        guard count > 0 else { return false }
        let current = min(max(codeTourStep(state), 0), count - 1)
        switch command {
        case CodeTourCommand.next:
            state.element[CodeTourState.step] = String((current + 1) % count)
        case CodeTourCommand.previous:
            state.element[CodeTourState.step] = String((current + count - 1) % count)
        case CodeTourCommand.toggleSteps:
            state.element[CodeTourState.steps] = state.element[CodeTourState.steps] == nil ? CodeTourState.shown : nil
        default:
            guard let index = CodeTourCommand.stepIndex(of: command), (0..<count).contains(index) else { return false }
            state.element[CodeTourState.step] = String(index)
            state.element[CodeTourState.steps] = nil
        }
        return true
    }
}
