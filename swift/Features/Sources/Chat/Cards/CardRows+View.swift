import DesignSystem
import Foundation
import Kit
import ModuleViews
import SwiftUI

/// The card of `show_view` (`ViewCard`), mapped onto the design system: the view the agent composed
/// from the catalogue of the modules, read as the inspector reads it (`ModuleNode`, which hides what
/// this app cannot draw) and drawn on the card. Its buttons are the actions of the card, which the
/// chrome draws in its footer; an ActionButton of the view, which would run an action of a module,
/// is hidden. It hosts no view and sends no answer; its one command folds or unfolds a list, which
/// the reader's state keeps.
extension CardRows {
    /// The keys of the state of the card that say a list is unfolded start with it, followed by
    /// the index of the list.
    static let viewFoldKey = "fold."

    /// The lists of a view the reader unfolded, by their index.
    static func viewUnfolded(_ state: CardRowState) -> Set<Int> {
        Set(state.element.keys.compactMap { $0.hasPrefix(viewFoldKey) ? Int($0.dropFirst(viewFoldKey.count)) : nil })
    }

    /// The view card laid out at width, in the state the reader left it in: its fallback when its
    /// view has nothing this app draws.
    static func view(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = viewContent(entry.card.view) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        let unfolded = viewUnfolded(state)
        return ConversationLayouts.card(
            header: header(entry, default: .moduleView), state: displayState(entry, locale: locale),
            isOpen: state.isOpen, isSending: state.isSending, buttons: [], actions: actionButtons(entry), width: width,
            locale: locale
        ) { ConversationLayouts.viewBody(content, unfolded: unfolded, width: $0, locale: locale) }
    }

    /// The view of a card as the design system draws it; nil when nothing of it is drawn.
    static func viewContent(_ card: Hubloo_V1_ViewCard) -> ViewCardContent? {
        guard card.hasView, let module = ModuleNode(card.view), let root = viewNode(module) else { return nil }
        if case .stack(let nodes) = root { return ViewCardContent(nodes: nodes) }
        return ViewCardContent(nodes: [root])
    }

    // One case per component of the catalogue: the switch grows with it, and stays exhaustive.
    // swiftlint:disable cyclomatic_complexity
    /// The node as the card draws it, nil for a button of a module and for a node left empty
    /// without it.
    static func viewNode(_ node: ModuleNode) -> ViewCardContent.Node? {
        switch node {
        case .section(let section):
            viewNodes(section.children).map {
                .section(
                    ViewCardContent.Section(
                        title: section.title, trailing: section.trailingText, link: section.link, children: $0))
            }
        case .row(let row):
            .row(viewRow(row))
        case .progressRow(let row):
            .progress(
                ViewCardContent.Progress(
                    label: row.label, fraction: row.fraction, value: row.value, tone: row.tone.map(viewTone)))
        case .collapsibleList(let list):
            viewNodes(list.children).map {
                .folded(
                    ViewCardContent.FoldedList(
                        visibleCount: list.visibleCount, moreLabel: list.moreLabel, children: $0))
            }
        case .status(let status):
            .status(status)
        case .diffStats(let stats):
            .diff(ViewCardContent.Diff(added: stats.added, removed: stats.removed))
        case .tile(let tile):
            .tile(ViewCardContent.Tile(label: tile.label, value: tile.value, unit: tile.unit, fraction: tile.fraction))
        case .externalLink(let link):
            .link(ViewCardContent.Link(label: link.label, url: link.url))
        case .actionButton:
            nil
        case .stack(let children):
            viewNodes(children).map(ViewCardContent.Node.stack)
        case .hStack(let stack):
            viewNodes(stack.children).map { .columns(ViewCardContent.Columns(children: $0, divided: stack.divided)) }
        }
    }
    // swiftlint:enable cyclomatic_complexity

    /// The nodes of children that have something to draw, nil when none has.
    static func viewNodes(_ children: [ModuleNode]) -> [ViewCardContent.Node]? {
        let nodes = children.compactMap(viewNode)
        return nodes.isEmpty ? nil : nodes
    }

    /// The row of a view. Its symbol is grey whatever its tone, as every symbol of a card.
    static func viewRow(_ row: ModuleRow) -> ViewCardContent.Row {
        let leading: ViewCardContent.Leading? =
            switch row.leading {
            case .status(let status): .status(status)
            case .symbol(let symbol, _): .symbol(symbol)
            case nil: nil
            }
        return ViewCardContent.Row(
            text: row.text, code: row.code, mono: row.mono, muted: row.muted, leading: leading,
            value: row.trailingValue, valueTone: row.trailingTone.map(viewTone),
            diff: row.trailingDiff.map { ViewCardContent.Diff(added: $0.added, removed: $0.removed) },
            link: row.link)
    }

    /// The tone of a value or a bar as the card draws it.
    static func viewTone(_ tone: ModuleTone) -> ViewTone {
        switch tone {
        case .secondary: .secondary
        case .accent: .accent
        case .success: .success
        case .warning: .warning
        case .danger: .danger
        case .merged: .merged
        }
    }

    /// The view the view card hosts in its slot: none, as it draws all it shows.
    @MainActor
    static func viewView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the view card sends: none, as it asks nothing.
    static func viewAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the view card: the line of a folded list folds or unfolds it, kept in the
    /// state of the card. Returns whether the state changed.
    @MainActor
    static func performView(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let prefix = ConversationLayouts.viewFoldPrefix
        guard command.hasPrefix(prefix), let index = Int(command.dropFirst(prefix.count)), index >= 0 else {
            return false
        }
        let key = viewFoldKey + String(index)
        if state.element[key] == nil {
            state.element[key] = "open"
        } else {
            state.element[key] = nil
        }
        return true
    }
}
