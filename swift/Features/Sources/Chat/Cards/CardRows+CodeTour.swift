import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `code_tour` (`CodeTourCard`), mapped onto the design system: the step the reader is
/// on, its code read when the card was shown, or the list of the steps. Its header says which step
/// it is and goes to the step before or after, or shows the list; a click on a line of the list
/// goes to its step, the keys 1 to 9 to a step and Return to the next. The path of a step opens its
/// file of the worksite on this Mac. The step, the list and the fold of a long step are the state
/// of the chat (`CardRowState.element`), never of the card. It hosts no view and sends no answer.
extension CardRows {
    /// The keys of what the code tour card keeps in `CardRowState.element`: the index of the step
    /// the reader is on, whether the list of the steps shows, and whether the step shows all its
    /// lines.
    enum CodeTourState {
        static let step = "step"
        static let steps = "steps"
        static let lines = "lines"
        static let shown = "shown"
    }

    /// The code tour card laid out at width, in the state the reader left it in.
    static func codeTour(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = codeTourContent(entry.card.codeTour, state: state, context: context) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        let header = header(
            entry, default: .codeTour, tag: ConversationLayouts.codeTourTag(content, locale: locale),
            trailing: ConversationLayouts.codeTourButtons(content, locale: locale))
        return ConversationLayouts.card(
            header: header, state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending,
            buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.codeTourBody(content, width: $0, locale: locale) }
    }

    /// The steps of a code tour as the design system draws them, on the step the reader left it
    /// on; nil for a tour without a step, which draws its fallback. The path of a step is a link
    /// when context finds its file in the worksite on this Mac.
    static func codeTourContent(
        _ tour: Hubloo_V1_CodeTourCard, state: CardRowState, context: CardContext
    ) -> CodeTourCardContent? {
        guard !tour.steps.isEmpty else { return nil }
        let steps = tour.steps.map { step in
            CodeTourCardContent.Step(
                title: step.title, path: step.path, startLine: Int(step.startLine),
                endLine: Int(max(step.endLine, step.startLine)), note: step.note, lines: step.lines,
                firstLine: Int(max(step.firstLine, 1)), opensFile: context.worksiteFile(step.path) != nil)
        }
        return CodeTourCardContent(
            steps: steps, current: codeTourStep(state), showsSteps: state.element[CodeTourState.steps] != nil,
            showsAllLines: state.element[CodeTourState.lines] != nil)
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

    /// Runs a command of the code tour card: goes to the next step or the one before, stopping at
    /// the ends, or to a step of the list or of a digit key, Return going to the next; shows or
    /// hides the list of the steps, or all the lines of a long step; opens the file of a step.
    /// Returns whether the state changed, which opening a file never does.
    @MainActor
    static func performCodeTour(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard let content = codeTourContent(entry.card.codeTour, state: state, context: context) else { return false }
        let steps = content.steps.indices
        let before = state
        switch command {
        case CodeTourCommand.next, CardKey.return:
            guard content.hasNext else { return false }
            goToStep(content.current + 1, state: &state)
        case CodeTourCommand.previous:
            guard content.hasPrevious else { return false }
            goToStep(content.current - 1, state: &state)
        case CodeTourCommand.toggleSteps:
            state.element[CodeTourState.steps] = content.showsSteps ? nil : CodeTourState.shown
        case CodeTourCommand.fold:
            state.element[CodeTourState.lines] = content.showsAllLines ? nil : CodeTourState.shown
        default:
            if let index = CodeTourCommand.openIndex(of: command), steps.contains(index) {
                context.openFile(content.steps[index].path)
                return false
            }
            let key = steps.first { CardKey.digit($0 + 1) == command }
            guard let index = CodeTourCommand.stepIndex(of: command) ?? key, steps.contains(index) else {
                return false
            }
            goToStep(index, state: &state)
        }
        return state != before
    }

    /// Goes to the step at index, its lines folded, the list of the steps closed.
    private static func goToStep(_ index: Int, state: inout CardRowState) {
        state.element[CodeTourState.step] = String(index)
        state.element[CodeTourState.steps] = nil
        state.element[CodeTourState.lines] = nil
    }
}
