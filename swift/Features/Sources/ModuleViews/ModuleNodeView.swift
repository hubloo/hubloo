import DesignSystem
import SwiftUI

/// ModuleNodeView draws a node of the view of a module with the components of the design system.
public struct ModuleNodeView: View {
    let node: ModuleNode
    let module: InspectorModule?
    let nested: Bool

    /// The view of node; module runs the actions of its buttons, which do nothing without one. A
    /// section nested in another drops its card.
    public init(_ node: ModuleNode, module: InspectorModule? = nil, nested: Bool = false) {
        self.node = node
        self.module = module
        self.nested = nested
    }

    public var body: some View {
        switch node {
        case .section(let section):
            SectionView(section: section, module: module, nested: nested)
        case .row(let row):
            RowView(row: row)
        case .progressRow(let row):
            ProgressRowView(row: row)
        case .collapsibleList(let list):
            CollapsibleList(
                IndexedNode.list(list.children), limit: list.visibleCount,
                label: list.moreLabel.map(FoldLabel.text) ?? .count
            ) {
                ModuleNodeView($0.node, module: module, nested: true)
            }
        case .status(let status):
            StatusIcon(status, size: .medium)
        case .diffStats(let stats):
            DiffStats(added: stats.added, removed: stats.removed)
        case .tile(let tile):
            Tile(tile.label, value: tile.value, unit: tile.unit, fraction: tile.fraction)
        case .externalLink(let link):
            ExternalLinkView(link: link)
        case .actionButton(let button):
            ActionButtonView(button: button, module: module)
        case .stack(let children):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(IndexedNode.list(children)) { ModuleNodeView($0.node, module: module, nested: true) }
            }
        case .hStack(let stack):
            HStackView(stack: stack, module: module)
        }
    }
}

/// IndexedNode identifies a child by its place among its siblings: the nodes carry no identity.
struct IndexedNode: Identifiable {
    let id: Int
    let node: ModuleNode

    static func list(_ nodes: [ModuleNode]) -> [IndexedNode] {
        nodes.enumerated().map { IndexedNode(id: $0.offset, node: $0.element) }
    }
}

/// SectionView draws a titled block; status, when given, stands right of its title, as the state of
/// the machine of its block.
struct SectionView: View {
    let section: ModuleSection
    let module: InspectorModule?
    let nested: Bool
    var status: ConnectionStatus?

    var body: some View {
        if nested {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                if let title = section.title {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                        Text(title).textStyle(.heading)
                        Spacer(minLength: Spacing.s)
                        accessory
                    }
                }
                children
            }
        } else {
            InspectorSection(section.title) {
                children
            } accessory: {
                accessory
            }
        }
    }

    private var accessory: some View {
        HStack(spacing: Spacing.xxs) {
            if let trailing = section.trailingText { Text(trailing).textStyle(.subtitle) }
            if let link = section.link { ExternalLinkButton(url: link) }
            if let status { ConnectionIcon(status, size: .small) }
        }
    }

    private var children: some View {
        ForEach(IndexedNode.list(section.children)) { ModuleNodeView($0.node, module: module, nested: true) }
    }
}

private struct RowView: View {
    let row: ModuleRow
    @State private var isHovered = false
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let link = row.link {
            Button {
                openURL(link)
            } label: {
                // The rows touch: the room a row keeps above and below its text holds the fill.
                content
                    .padding(.horizontal, Spacing.xs)
                    .background(isHovered ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.tight))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .tracksHover($isHovered)
            .padding(.horizontal, -Spacing.xs)
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        if let tooltip = row.tooltip {
            line.help(tooltip)
        } else {
            line
        }
    }

    private var line: some View {
        Row(row.text, code: row.code, mono: row.mono, muted: row.muted) {
            switch row.leading {
            case .status(let status): StatusIcon(status, size: .medium)
            case .symbol(let symbol, let tone): RowIcon(symbol, tint: tone?.color(in: theme))
            case nil: RowIcon(nil)
            }
        } trailing: {
            HStack(spacing: Spacing.xxs) {
                if row.trailingSince != nil {
                    // A time still running goes on between two views of the module.
                    TimelineView(.everyMinute) { context in
                        trailing(row.trailingText(at: context.date))
                    }
                } else {
                    trailing(row.trailingValue)
                }
                if let diff = row.trailingDiff {
                    DiffStats(added: diff.added, removed: diff.removed)
                }
            }
        }
    }
}

extension RowView {
    @ViewBuilder fileprivate func trailing(_ value: String?) -> some View {
        if let value {
            Text(value).textStyle(.subtitle, tone: row.trailingTone?.textTone ?? .secondary)
                .accessibilityLabel(ModuleRow.spoken(value))
        }
    }
}

private struct ExternalLinkView: View {
    let link: ModuleExternalLink
    @State private var isHovered = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            Text(link.label)
                .textStyle(.subtitle, tone: isHovered ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            ExternalLinkButton(url: link.url)
        }
        .contentShape(.rect)
        .tracksHover($isHovered)
        .help(link.url.absoluteString)
        .onTapGesture { openURL(link.url) }
    }
}

private struct ProgressRowView: View {
    let row: ModuleProgressRow
    @Environment(\.theme) private var theme

    var body: some View {
        ProgressRow(row.label, fraction: row.fraction, value: row.value, tint: row.tone?.color(in: theme))
    }
}

private struct ActionButtonView: View {
    let button: ModuleActionButton
    let module: InspectorModule?
    @Environment(\.moduleActions) private var actions
    /// The action that waits for the user to answer the question of the button.
    @State private var confirming: ModuleAction?

    var body: some View {
        let action = module?.action(button)
        let failure = action.flatMap { actions?.failureHelp($0) }
        HStack(spacing: Spacing.xxs) {
            actionButton(action)
            if let failure {
                StatusIcon(.failed, size: .small)
                    .help(failure)
                    .accessibilityLabel(failure)
            }
        }
    }

    private func actionButton(_ action: ModuleAction?) -> some View {
        ActionButton(
            button.label, style: button.style, isRunning: action.map { actions?.isRunning($0) ?? false } ?? false,
            isDisabled: button.disabled || action == nil || actions == nil
        ) {
            switch button.tap {
            case .ignore: break
            case .ask: confirming = action
            case .run: run(action)
            }
        }
        .confirmation(confirmation, subject: $confirming) { action in
            if button.tap != .ignore { run(action) }
        }
    }

    /// The question the button asks before its action runs, nil when it runs at once.
    private var confirmation: Confirmation? {
        if case .ask(let confirmation) = button.tap { return confirmation }
        return nil
    }

    /// Starts action unless it already runs: the dialog may answer after a first click ran it.
    private func run(_ action: ModuleAction?) {
        guard let action, let actions, !actions.isRunning(action) else { return }
        actions.start(action)
    }
}

private struct HStackView: View {
    let stack: ModuleHStack
    let module: InspectorModule?
    @Environment(\.theme) private var theme

    var body: some View {
        if stack.drawsTilesInline {
            // A line too narrow for every value, with room left for its bars, lays them one under
            // the other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.s) { children(divided: stack.divided) }
                VStack(alignment: .leading, spacing: 0) { children(divided: false) }
            }
        } else {
            HStack(spacing: Spacing.s) { children(divided: stack.divided) }
        }
    }

    @ViewBuilder private func children(divided: Bool) -> some View {
        ForEach(IndexedNode.list(stack.children)) { child in
            if divided && child.id > 0 {
                Rectangle()
                    .fill(theme.separator)
                    .frame(width: Spacing.hairline, height: Size.divider)
            }
            switch (stack.drawsTilesInline, child.node) {
            case (true, .tile(let tile)):
                InlineTile(tile.label, value: tile.value, unit: tile.unit, fraction: tile.fraction)
            case (true, .progressRow(let row)):
                InlineTile(
                    row.label, value: row.value ?? Format.percent(row.fraction), fraction: row.fraction,
                    tint: row.tone?.color(in: theme))
            default:
                ModuleNodeView(child.node, module: module, nested: true)
            }
        }
    }
}
