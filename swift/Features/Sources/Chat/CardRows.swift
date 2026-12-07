import DesignSystem
import Foundation
import Kit
import SwiftUI

/// CardRows maps the cards the agent shows onto the chrome of the design system. Each element maps
/// its own card in a file of its own, `Cards/CardRows+<Element>.swift`, through four seams, each
/// handed the entry, the state the reader left the card in (`CardRowState`, whose `element` holds
/// what the element keeps) and the context of the card (`CardContext`: its machine and session,
/// the folder its agent works in and whether its machine is this Mac, the reading size, the assets
/// fetched so far, and the ways back into the chat: answer, decline, perform, confirm, a file of an
/// asset and Quick Look):
///
/// - `<element>(_:state:context:width:locale:)`, its layout, on any thread;
/// - `<element>View(_:state:context:)`, the view it hosts in `CardCommand.slot(entry.id)`, if any;
/// - `<element>Answer(for:state:context:)`, the answer `CardCommand.answer` sends, if any;
/// - `perform<Element>(_:entry:state:context:)`, the commands of its own, a click on a hit, a key
///   (`CardKey`) or a command its view sends (`CardContext.perform`), which change its state or
///   answer through the context. What it changes after an await lands on the state as the reader
///   left it meanwhile, field by field and key by key of `element`.
///
/// The switches here call them by the case of the body, so an element never edits this file, the
/// dispatch of the chat nor any file of the chat it shares with the others. Its commands start with
/// `commandPrefix`, as those of the chrome (`CardCommand`), so the conversation hands them to the
/// card, and never name a command of the chrome.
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
    static func layout(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard entry.card.componentVersion <= componentVersion else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return switch entry.card.body {
        case .image: image(entry, state: state, context: context, width: width, locale: locale)
        case .compare: compare(entry, state: state, context: context, width: width, locale: locale)
        case .recording: recording(entry, state: state, context: context, width: width, locale: locale)
        case .filePreview: filePreview(entry, state: state, context: context, width: width, locale: locale)
        case .view: view(entry, state: state, context: context, width: width, locale: locale)
        case .metrics: metrics(entry, state: state, context: context, width: width, locale: locale)
        case .chart: chart(entry, state: state, context: context, width: width, locale: locale)
        case .table: table(entry, state: state, context: context, width: width, locale: locale)
        case .diagram: diagram(entry, state: state, context: context, width: width, locale: locale)
        case .codeTour: codeTour(entry, state: state, context: context, width: width, locale: locale)
        case .diff: diff(entry, state: state, context: context, width: width, locale: locale)
        case .timeline: timeline(entry, state: state, context: context, width: width, locale: locale)
        case .approval: approval(entry, state: state, context: context, width: width, locale: locale)
        case .choice: choice(entry, state: state, context: context, width: width, locale: locale)
        case .form: form(entry, state: state, context: context, width: width, locale: locale)
        case .annotation: annotation(entry, state: state, context: context, width: width, locale: locale)
        case .deck: deck(entry, state: state, context: context, width: width, locale: locale)
        case .summary: summary(entry, state: state, context: context, width: width, locale: locale)
        case .open: open(entry, state: state, context: context, width: width, locale: locale)
        case nil: fallback(entry, state: state, width: width, locale: locale)
        }
    }

    /// The view SwiftUI draws in the slot of the card of an entry, `CardCommand.slot(entry.id)`,
    /// once the reader activated it; nil for a card that hosts none. It answers through the context.
    @MainActor
    static func hostedView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        switch entry.card.body {
        case .image: imageView(entry, state: state, context: context)
        case .compare: compareView(entry, state: state, context: context)
        case .recording: recordingView(entry, state: state, context: context)
        case .filePreview: filePreviewView(entry, state: state, context: context)
        case .view: viewView(entry, state: state, context: context)
        case .metrics: metricsView(entry, state: state, context: context)
        case .chart: chartView(entry, state: state, context: context)
        case .table: tableView(entry, state: state, context: context)
        case .diagram: diagramView(entry, state: state, context: context)
        case .codeTour: codeTourView(entry, state: state, context: context)
        case .diff: diffView(entry, state: state, context: context)
        case .timeline: timelineView(entry, state: state, context: context)
        case .approval: approvalView(entry, state: state, context: context)
        case .choice: choiceView(entry, state: state, context: context)
        case .form: formView(entry, state: state, context: context)
        case .annotation: annotationView(entry, state: state, context: context)
        case .deck: deckView(entry, state: state, context: context)
        case .summary: summaryView(entry, state: state, context: context)
        case .open: openView(entry, state: state, context: context)
        case nil: nil
        }
    }

    /// The answer `CardCommand.answer` sends for the card of an entry, from what the reader chose
    /// in it, which its state holds; nil for a card that sends none that way.
    static func answer(for entry: CardEntry, state: CardRowState, context: CardContext) -> Hubloo_V1_CardAnswer? {
        switch entry.card.body {
        case .image: imageAnswer(for: entry, state: state, context: context)
        case .compare: compareAnswer(for: entry, state: state, context: context)
        case .recording: recordingAnswer(for: entry, state: state, context: context)
        case .filePreview: filePreviewAnswer(for: entry, state: state, context: context)
        case .view: viewAnswer(for: entry, state: state, context: context)
        case .metrics: metricsAnswer(for: entry, state: state, context: context)
        case .chart: chartAnswer(for: entry, state: state, context: context)
        case .table: tableAnswer(for: entry, state: state, context: context)
        case .diagram: diagramAnswer(for: entry, state: state, context: context)
        case .codeTour: codeTourAnswer(for: entry, state: state, context: context)
        case .diff: diffAnswer(for: entry, state: state, context: context)
        case .timeline: timelineAnswer(for: entry, state: state, context: context)
        case .approval: approvalAnswer(for: entry, state: state, context: context)
        case .choice: choiceAnswer(for: entry, state: state, context: context)
        case .form: formAnswer(for: entry, state: state, context: context)
        case .annotation: annotationAnswer(for: entry, state: state, context: context)
        case .deck: deckAnswer(for: entry, state: state, context: context)
        case .summary: summaryAnswer(for: entry, state: state, context: context)
        case .open: openAnswer(for: entry, state: state, context: context)
        case nil: nil
        }
    }

    /// Runs a command of the card of an entry that the chrome does not run itself, as a button of
    /// its header or a click in its body: the element changes its state, which the chat keeps and
    /// lays the card out in, or answers through the context. Returns whether the state changed.
    @MainActor
    static func perform(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        switch entry.card.body {
        case .image: await performImage(command, entry: entry, state: &state, context: context)
        case .compare: await performCompare(command, entry: entry, state: &state, context: context)
        case .recording: await performRecording(command, entry: entry, state: &state, context: context)
        case .filePreview: await performFilePreview(command, entry: entry, state: &state, context: context)
        case .view: await performView(command, entry: entry, state: &state, context: context)
        case .metrics: await performMetrics(command, entry: entry, state: &state, context: context)
        case .chart: await performChart(command, entry: entry, state: &state, context: context)
        case .table: await performTable(command, entry: entry, state: &state, context: context)
        case .diagram: await performDiagram(command, entry: entry, state: &state, context: context)
        case .codeTour: await performCodeTour(command, entry: entry, state: &state, context: context)
        case .diff: await performDiff(command, entry: entry, state: &state, context: context)
        case .timeline: await performTimeline(command, entry: entry, state: &state, context: context)
        case .approval: await performApproval(command, entry: entry, state: &state, context: context)
        case .choice: await performChoice(command, entry: entry, state: &state, context: context)
        case .form: await performForm(command, entry: entry, state: &state, context: context)
        case .annotation: await performAnnotation(command, entry: entry, state: &state, context: context)
        case .deck: await performDeck(command, entry: entry, state: &state, context: context)
        case .summary: await performSummary(command, entry: entry, state: &state, context: context)
        case .open: await performOpen(command, entry: entry, state: &state, context: context)
        case nil: false
        }
    }
    // swiftlint:enable cyclomatic_complexity

    // MARK: - What every element shares

    /// The card drawn on the chrome as its title and its fallback text, where it stands, with the
    /// buttons the agent put on it and, while it waits, the decline its footer offers, "Refuse…"
    /// unless given: a body the app does not know, as a newer service sends, a card of a later
    /// catalogue, or an element that draws its card so.
    static func fallback(
        _ entry: CardEntry, state: CardRowState, width: CGFloat, locale: Locale, decline: CardDecline? = nil
    ) -> RowLayout {
        let card = entry.card
        let footer = actionsFooter(entry, decline: card.state == .waiting ? decline ?? .refuse(locale: locale) : nil)
        return ConversationLayouts.card(
            header: header(entry), state: displayState(entry, locale: locale), isOpen: state.isOpen, footer: footer,
            width: width, locale: locale
        ) { CardBody.text(card.fallbackText, width: $0) }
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

    /// The footer of a card: decline, then the buttons the agent put on it, whose click sends it a
    /// message, in their order; nil for a card without any.
    static func actionsFooter(_ entry: CardEntry, decline: CardDecline? = nil) -> CardFooter? {
        let buttons = entry.card.actions.map {
            CardFooterButton(title: $0.label, command: CardCommand.act($0.actionID), style: buttonStyle($0.style))
        }
        return buttons.isEmpty && decline == nil ? nil : CardFooter(decline: decline, buttons: buttons)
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
