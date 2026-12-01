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
        MessageSelection {
            MarkdownBlocksView(blocks: blocks, tone: tone, depth: 0)
        }
    }
}

/// Gives the texts of a message a selection group of their own when no conversation gave them
/// one, so a selection still runs through the whole message.
struct MessageSelection<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.textSelectionGroup) private var shared
    @State private var own = TextSelectionGroup()

    var body: some View {
        if let shared {
            content.environment(\.textSelectionGroup, shared)
        } else {
            // The message alone is the document: its texts read under its index, which ⌘A selects.
            content.selectionIndex(0).environment(\.textSelectionGroup, own)
        }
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
    @Environment(\.selectionJoiner) private var joiner

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block, tone: tone, depth: depth)
                    .selectionIndex(index, joiner: index == 0 ? joiner : depth > 0 ? .line : .block)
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

    @Environment(\.selectionJoiner) private var joiner

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    marker(index: index, item: item)
                        .frame(minWidth: Spacing.l, alignment: .trailing)
                    MarkdownBlocksView(blocks: DrawnBlock.blocks(item.blocks), tone: tone, depth: depth + 1)
                        .selectionIndex(index, joiner: index == 0 ? joiner : .line)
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
/// aligned as its delimiter row says. A narrow table widens its columns in proportion to fill the
/// well; a wide one scrolls sideways, and a long cell wraps.
private struct MarkdownTableView: View {
    let table: MarkdownTable
    let tone: TextTone
    /// The width of the well, which a narrower table fills.
    @State private var viewport: CGFloat = 0
    @Environment(\.selectionJoiner) private var joiner
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal) {
            TableLayout(columns: table.alignments.count, minWidth: max(viewport - 2 * Spacing.xxs, 0)) {
                ForEach(Array(([table.header] + table.rows).enumerated()), id: \.offset) { row, cells in
                    ForEach(0..<table.alignments.count, id: \.self) { column in
                        cell(column < cells.count ? cells[column] : AttributedString(), row: row, column: column)
                    }
                }
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.xxs)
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

    private func cell(_ text: AttributedString, row: Int, column: Int) -> some View {
        let alignment = table.alignments[column]
        return CappedWidth(maximum: Size.tableCell) {
            InlineText(
                text, role: .text, tone: tone, weight: row == 0 ? .semibold : nil,
                alignment: Self.textAlignment(alignment))
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xs)
        .frame(
            maxWidth: .infinity, maxHeight: .infinity,
            alignment: Alignment(horizontal: Self.alignment(alignment), vertical: .center)
        )
        .overlay(alignment: .top) {
            if row > 0 {
                Rectangle().fill(row == 1 ? theme.rule : theme.separator).frame(height: Spacing.hairline)
            }
        }
        // The cell reads at row, then column: the modifier written first applies innermost.
        .selectionIndex(column, joiner: column > 0 ? .cell : row == 0 ? joiner : .line)
        .selectionIndex(row)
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

/// Lays out the cells of a table, row by row, in columns as wide as their widest cell. Columns
/// narrower together than minWidth widen in proportion to their width until they fill it.
struct TableLayout: Layout {
    let columns: Int
    let minWidth: CGFloat

    struct Grid: Equatable {
        var widths: [CGFloat]
        var heights: [CGFloat]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let grid = grid(subviews)
        return CGSize(width: grid.widths.reduce(0, +), height: grid.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let grid = grid(subviews)
        var top = bounds.minY
        for row in grid.heights.indices {
            var left = bounds.minX
            for column in grid.widths.indices {
                let index = row * columns + column
                guard index < subviews.count else { return }
                subviews[index].place(
                    at: CGPoint(x: left, y: top),
                    proposal: ProposedViewSize(width: grid.widths[column], height: grid.heights[row]))
                left += grid.widths[column]
            }
            top += grid.heights[row]
        }
    }

    private func grid(_ subviews: Subviews) -> Grid {
        guard columns > 0 else { return Grid(widths: [], heights: []) }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        let widths = Self.widths(ideals: ideals, columns: columns, minWidth: minWidth)
        let rows = (subviews.count + columns - 1) / columns
        let heights = (0..<rows).map { row in
            (0..<columns).reduce(CGFloat(0)) { height, column in
                let index = row * columns + column
                guard index < subviews.count else { return height }
                return max(
                    height, subviews[index].sizeThatFits(ProposedViewSize(width: widths[column], height: nil)).height)
            }
        }
        return Grid(widths: widths, heights: heights)
    }

    /// The width of each column, from the ideal widths of the cells, row by row: the widest of its
    /// cells, all widened in proportion when together they fall short of minWidth.
    static func widths(ideals: [CGFloat], columns: Int, minWidth: CGFloat) -> [CGFloat] {
        var widths = Array(repeating: CGFloat(0), count: columns)
        for (index, width) in ideals.enumerated() {
            widths[index % columns] = max(widths[index % columns], ceil(width))
        }
        let total = widths.reduce(0, +)
        guard total > 0, total < minWidth else { return widths }
        return widths.map { $0 * minWidth / total }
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
