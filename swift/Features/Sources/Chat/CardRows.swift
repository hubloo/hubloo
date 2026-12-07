import Composer
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// CardRows maps the cards the agent shows onto the chrome of the design system. Each element maps
/// its own card in a file of its own, `Cards/CardRows+<Element>.swift`: its layout, the view it
/// hosts, the answer it sends and the commands it runs. The switches here call them by the case of
/// the body, so an element never edits this file, nor the dispatch of the chat. Its commands start
/// with `commandPrefix`, as those of the chrome (`CardCommand`), so the conversation hands them to
/// the card.
enum CardRows {
    /// The version of the catalogue of the cards this app draws: a card that needs a later one draws
    /// its title and its fallback text.
    static let componentVersion: Int32 = 1

    /// The commands of a card, those of its chrome and of its element, start with it.
    static let commandPrefix = "card/"

    // MARK: - The switches over the elements

    // One case per element of the cards: each switch grows with them, and stays exhaustive.
    // swiftlint:disable cyclomatic_complexity

    /// The card of an entry laid out at width, in the state the reader left it in, on any thread.
    static func layout(_ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale) -> RowLayout {
        guard entry.card.componentVersion <= componentVersion else { return fallback(entry, width: width) }
        return switch entry.card.body {
        case .image: image(entry, state: state, width: width, locale: locale)
        case .compare: compare(entry, state: state, width: width, locale: locale)
        case .recording: recording(entry, state: state, width: width, locale: locale)
        case .filePreview: filePreview(entry, state: state, width: width, locale: locale)
        case .view: view(entry, state: state, width: width, locale: locale)
        case .metrics: metrics(entry, state: state, width: width, locale: locale)
        case .chart: chart(entry, state: state, width: width, locale: locale)
        case .table: table(entry, state: state, width: width, locale: locale)
        case .diagram: diagram(entry, state: state, width: width, locale: locale)
        case .codeTour: codeTour(entry, state: state, width: width, locale: locale)
        case .diff: diff(entry, state: state, width: width, locale: locale)
        case .timeline: timeline(entry, state: state, width: width, locale: locale)
        case .approval: approval(entry, state: state, width: width, locale: locale)
        case .choice: choice(entry, state: state, width: width, locale: locale)
        case .form: form(entry, state: state, width: width, locale: locale)
        case .annotation: annotation(entry, state: state, width: width, locale: locale)
        case .deck: deck(entry, state: state, width: width, locale: locale)
        case .summary: summary(entry, state: state, width: width, locale: locale)
        case .open: open(entry, state: state, width: width, locale: locale)
        case nil: fallback(entry, width: width)
        }
    }

    /// The view SwiftUI draws in the slot of the card of an entry, `CardCommand.slot(entry.id)`,
    /// once the reader activated it; nil for a card that hosts none. Its commands go through
    /// commands.
    @MainActor
    static func hostedView(_ entry: CardEntry, commands: any SessionCommands) -> AnyView? {
        switch entry.card.body {
        case .image: imageView(entry, commands: commands)
        case .compare: compareView(entry, commands: commands)
        case .recording: recordingView(entry, commands: commands)
        case .filePreview: filePreviewView(entry, commands: commands)
        case .view: viewView(entry, commands: commands)
        case .metrics: metricsView(entry, commands: commands)
        case .chart: chartView(entry, commands: commands)
        case .table: tableView(entry, commands: commands)
        case .diagram: diagramView(entry, commands: commands)
        case .codeTour: codeTourView(entry, commands: commands)
        case .diff: diffView(entry, commands: commands)
        case .timeline: timelineView(entry, commands: commands)
        case .approval: approvalView(entry, commands: commands)
        case .choice: choiceView(entry, commands: commands)
        case .form: formView(entry, commands: commands)
        case .annotation: annotationView(entry, commands: commands)
        case .deck: deckView(entry, commands: commands)
        case .summary: summaryView(entry, commands: commands)
        case .open: openView(entry, commands: commands)
        case nil: nil
        }
    }

    /// The answer `CardCommand.answer` sends for the card of an entry; nil for a card that sends
    /// none that way.
    static func answer(for entry: CardEntry) -> Hubloo_V1_CardAnswer? {
        switch entry.card.body {
        case .image: imageAnswer(for: entry)
        case .compare: compareAnswer(for: entry)
        case .recording: recordingAnswer(for: entry)
        case .filePreview: filePreviewAnswer(for: entry)
        case .view: viewAnswer(for: entry)
        case .metrics: metricsAnswer(for: entry)
        case .chart: chartAnswer(for: entry)
        case .table: tableAnswer(for: entry)
        case .diagram: diagramAnswer(for: entry)
        case .codeTour: codeTourAnswer(for: entry)
        case .diff: diffAnswer(for: entry)
        case .timeline: timelineAnswer(for: entry)
        case .approval: approvalAnswer(for: entry)
        case .choice: choiceAnswer(for: entry)
        case .form: formAnswer(for: entry)
        case .annotation: annotationAnswer(for: entry)
        case .deck: deckAnswer(for: entry)
        case .summary: summaryAnswer(for: entry)
        case .open: openAnswer(for: entry)
        case nil: nil
        }
    }

    /// Runs a command of the card of an entry that the chrome does not run itself, as a button of
    /// its header or a click in its body: the element changes state, which the chat keeps and lays
    /// the card out in, or sends commands. Returns whether the element took the command.
    @MainActor
    static func perform(
        _ command: String, entry: CardEntry, state: inout CardRowState, commands: any SessionCommands
    ) -> Bool {
        switch entry.card.body {
        case .image: performImage(command, entry: entry, state: &state, commands: commands)
        case .compare: performCompare(command, entry: entry, state: &state, commands: commands)
        case .recording: performRecording(command, entry: entry, state: &state, commands: commands)
        case .filePreview: performFilePreview(command, entry: entry, state: &state, commands: commands)
        case .view: performView(command, entry: entry, state: &state, commands: commands)
        case .metrics: performMetrics(command, entry: entry, state: &state, commands: commands)
        case .chart: performChart(command, entry: entry, state: &state, commands: commands)
        case .table: performTable(command, entry: entry, state: &state, commands: commands)
        case .diagram: performDiagram(command, entry: entry, state: &state, commands: commands)
        case .codeTour: performCodeTour(command, entry: entry, state: &state, commands: commands)
        case .diff: performDiff(command, entry: entry, state: &state, commands: commands)
        case .timeline: performTimeline(command, entry: entry, state: &state, commands: commands)
        case .approval: performApproval(command, entry: entry, state: &state, commands: commands)
        case .choice: performChoice(command, entry: entry, state: &state, commands: commands)
        case .form: performForm(command, entry: entry, state: &state, commands: commands)
        case .annotation: performAnnotation(command, entry: entry, state: &state, commands: commands)
        case .deck: performDeck(command, entry: entry, state: &state, commands: commands)
        case .summary: performSummary(command, entry: entry, state: &state, commands: commands)
        case .open: performOpen(command, entry: entry, state: &state, commands: commands)
        case nil: false
        }
    }
    // swiftlint:enable cyclomatic_complexity

    // MARK: - What every element shares

    /// The card drawn as its title and its fallback text, in the chrome: a body the app does not
    /// know, as a newer service sends, a card of a later catalogue, or an element that draws its
    /// card so.
    static func fallback(_ entry: CardEntry, width: CGFloat) -> RowLayout {
        ConversationLayouts.fallbackCard(header: header(entry), text: entry.card.fallbackText, width: width)
    }

    /// The header of a card: the symbol it names, else symbol, its title, then the tag and the
    /// buttons its element gives it.
    static func header(
        _ entry: CardEntry, default symbol: Symbol = .card, tag: String? = nil, trailing: [CardHeaderButton] = []
    ) -> CardHeader {
        CardHeader(
            symbol: self.symbol(of: entry.card, default: symbol), title: entry.card.title, tag: tag,
            trailing: trailing)
    }

    /// The symbol a card names, by the raw name of the design system; the given one for a name the
    /// design system does not hold or an empty one.
    static func symbol(of card: Hubloo_V1_Card, default symbol: Symbol = .card) -> Symbol {
        Symbol(rawValue: card.symbol) ?? symbol
    }

    /// Where a card stands, as the chrome draws it, its times written for the reader. summary is the
    /// answer of an answered card in a few words, which its element writes; an answer the user typed
    /// in the composer says itself.
    static func displayState(_ entry: CardEntry, summary: String = "", locale: Locale) -> CardDisplayState {
        let card = entry.card
        let time = card.hasAnswerTime ? Self.time(card.answerTime.date, locale: locale) : ""
        switch card.state {
        case .waiting:
            return .waiting
        case .answered:
            if case .text(let text) = card.answer.answer { return .answered(summary: text, time: time) }
            return .answered(summary: summary, time: time)
        case .declined:
            return .declined(comment: card.answer.comment.isEmpty ? nil : card.answer.comment, time: time)
        case .cancelled:
            return .cancelled(time: time)
        case .lost:
            return .lost(time: time)
        case .shown, .unspecified, .UNRECOGNIZED:
            return .shown
        }
    }

    /// A time as a settled card writes it: the hour of today, the day and the hour before.
    static func time(_ date: Date, locale: Locale, now: Date = .now) -> String {
        let style: Date.FormatStyle =
            Calendar.current.isDate(date, inSameDayAs: now)
            ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated).hour().minute()
        return date.formatted(style.locale(locale))
    }

    /// The footer of the buttons of a card whose click sends the agent a message, in their order;
    /// nil for a card without any.
    static func actionsFooter(_ entry: CardEntry) -> CardFooter? {
        let buttons = entry.card.actions.map {
            CardFooterButton(title: $0.label, command: CardCommand.act($0.actionID), style: buttonStyle($0.style))
        }
        return buttons.isEmpty ? nil : CardFooter(decline: nil, buttons: buttons)
    }

    /// The emphasis of a button of a card, as the agent asked for it.
    static func buttonStyle(_ style: Hubloo_V1_ActionButtonStyle) -> CardButtonStyle {
        switch style {
        case .primary: .primary
        case .destructive: .danger
        case .secondary, .unspecified, .UNRECOGNIZED: .secondary
        }
    }

    /// What VoiceOver reads of a card: its title and where it stands, then its text.
    static func accessibilityText(_ entry: CardEntry, locale: Locale) -> String {
        let state = AccessibilityText.card(
            title: entry.card.title, state: displayState(entry, locale: locale), locale: locale)
        return [state, entry.card.fallbackText].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
