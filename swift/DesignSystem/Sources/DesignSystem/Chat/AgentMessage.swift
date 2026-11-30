import SwiftUI

/// A message of the agent laid out from its rendered blocks, as GitHub draws Markdown: headings,
/// paragraphs, lists and tasks, quotes, tables, rules and blocks of code.
public struct AgentMessage: View {
    let blocks: [DrawnBlock]
    let tone: TextTone

    /// The message of the given rendered blocks.
    public init(_ rendered: RenderedMarkdown, tone: TextTone = .primary) {
        blocks = DrawnBlock.blocks(of: rendered)
        self.tone = tone
    }

    init(blocks: [DrawnBlock], tone: TextTone = .primary) {
        self.blocks = blocks
        self.tone = tone
    }

    public var body: some View {
        MarkdownBlocksView(blocks: blocks, tone: tone, depth: 0)
    }
}

/// DrawnBlock is a block as a view holds it: with its source when it was parsed, which SwiftUI
/// compares in place of the block at every update of the message, so a message being written
/// compares the bytes of its blocks, or their pointers, rather than their attributed strings.
struct DrawnBlock: Equatable {
    let block: MarkdownBlock
    let source: BlockSource?

    static func blocks(of rendered: RenderedMarkdown) -> [DrawnBlock] {
        zip(rendered.blocks, rendered.sources).map { DrawnBlock(block: $0, source: $1) }
    }

    static func blocks(_ blocks: [MarkdownBlock]) -> [DrawnBlock] {
        blocks.map { DrawnBlock(block: $0, source: nil) }
    }

    static func == (lhs: DrawnBlock, rhs: DrawnBlock) -> Bool {
        if let left = lhs.source, let right = rhs.source { return left == right }
        return lhs.block == rhs.block
    }
}

/// Blocks laid out one under the other. Each keeps its place as the text grows, so the blocks
/// of a text being written are updated rather than drawn again.
struct MarkdownBlocksView: View {
    let blocks: [DrawnBlock]
    let tone: TextTone
    /// How deep in lists the blocks are, which picks the bullets.
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, tone: tone, depth: depth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    let block: DrawnBlock
    let tone: TextTone
    let depth: Int
    @Environment(\.theme) private var theme

    var body: some View {
        switch block.block {
        case .paragraph(let text):
            InlineText(text, role: .text, tone: tone)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .heading(let level, let text):
            InlineText(text, role: .heading(level), tone: tone)
                .padding(.top, level <= 2 ? Spacing.xs : Spacing.xxxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .code(let snippet):
            CodeBlock(snippet)
        case .quote(let blocks):
            MarkdownBlocksView(blocks: DrawnBlock.blocks(blocks), tone: .secondary, depth: depth)
                .padding(.leading, Spacing.m)
                .background(alignment: .leading) {
                    Capsule().fill(theme.rule).frame(width: Spacing.xxxs)
                }
        case .list(let list):
            MarkdownListView(list: list, tone: tone, depth: depth)
        case .table(let table):
            MarkdownTableView(table: table, tone: tone)
        case .rule:
            Rectangle()
                .fill(theme.rule)
                .frame(height: Spacing.hairline)
                .padding(.vertical, Spacing.xxs)
        }
    }
}

/// A list: its markers in a column, numbers, bullets by depth or the boxes of tasks.
private struct MarkdownListView: View {
    let list: MarkdownList
    let tone: TextTone
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    marker(index: index, item: item)
                        .frame(minWidth: Spacing.l, alignment: .trailing)
                    MarkdownBlocksView(blocks: DrawnBlock.blocks(item.blocks), tone: tone, depth: depth + 1)
                }
            }
        }
    }

    @ViewBuilder
    private func marker(index: Int, item: MarkdownListItem) -> some View {
        if let isChecked = item.isChecked {
            Image(isChecked ? .taskDone : .taskPending)
                .readingStyle(.text, tone: isChecked ? .accent : .secondary)
                .accessibilityLabel(AccessibilityText.checkbox(isChecked))
        } else if let start = list.start {
            Text(verbatim: "\(start + index).").readingStyle(.text, tone: .secondary).monospacedDigit()
        } else {
            Text(verbatim: Self.bullets[depth % Self.bullets.count]).readingStyle(.text, tone: .secondary)
        }
    }

    private static let bullets = ["•", "◦", "▪︎"]
}

/// A table in a well: its header in bold over a rule, its rows apart by thin lines, each column
/// aligned as its delimiter row says. A wide table scrolls sideways, and a long cell wraps.
private struct MarkdownTableView: View {
    let table: MarkdownTable
    let tone: TextTone
    /// The width of the well, which a narrower table fills by widening its last column, so its rules
    /// run from edge to edge.
    @State private var viewport: CGFloat = 0
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { column, text in
                        cell(text, column: column, weight: .semibold)
                            .gridColumnAlignment(Self.alignment(table.alignments[column]))
                    }
                }
                line(theme.rule)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { line(theme.separator) }
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                            cell(text, column: column, weight: nil)
                        }
                    }
                }
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.xxs)
            .frame(minWidth: viewport, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            viewport = $0
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.well)
        .padding(Spacing.inset)
        .surface(.group)
    }

    private func cell(_ text: AttributedString, column: Int, weight: Font.Weight?) -> some View {
        CappedWidth(maximum: Size.tableCell) {
            InlineText(text, role: .text, tone: tone, weight: weight)
                .multilineTextAlignment(Self.textAlignment(table.alignments[column]))
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xs)
        .frame(
            maxWidth: column == table.header.count - 1 ? .infinity : nil,
            alignment: Alignment(horizontal: Self.alignment(table.alignments[column]), vertical: .center))
    }

    private func line(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(height: Spacing.hairline)
            .gridCellUnsizedAxes(.horizontal)
    }

    private static func alignment(_ alignment: MarkdownAlignment) -> HorizontalAlignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private static func textAlignment(_ alignment: MarkdownAlignment) -> TextAlignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Lays out its content at most the given width wide, even where the width offered is unbounded,
/// as in a view scrolling sideways: a long text wraps there rather than running on one line.
private struct CappedWidth: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? maximum, maximum)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private let previewMarkdown = """
    ## Résumé
    Le middleware `requireAuth` protège **toutes** les routes, ~~sauf~~ y compris `/health` :
    1. les 12 tests passent
    2. la PR est ouverte sur https://github.com/hubloo/hubloo
       - relue par *l'équipe*
    - [x] tests
    - [ ] doc

    | Fichier | Rôle | Lignes |
    |:---|:---:|---:|
    | `auth.ts` | **middleware** | 42 |
    | `users.ts` | routes | 128 |

    > Le token est vérifié une seule fois.

    ---

    ```ts
    // Five tries a minute.
    export const limiter = rateLimit({ windowMs: 60_000, max: 5 })
    ```
    """

#Preview("Light") {
    ScrollView { AgentMessage(.render(previewMarkdown)).padding(Spacing.m) }.previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    ScrollView { AgentMessage(.render(previewMarkdown)).padding(Spacing.m) }.previewSurface(.dark, width: Size.chat)
}
