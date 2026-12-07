import Foundation

#if os(macOS)
    import AppKit
#endif

/// ViewTone is the color a view card gives a value or a bar, among the roles of the theme. A tone
/// only repeats what the text says: VoiceOver says it in words.
public enum ViewTone: Sendable, Hashable, CaseIterable {
    /// The grey of secondary text.
    case secondary
    /// The accent.
    case accent
    /// It went well.
    case success
    /// It needs the attention of the reader.
    case warning
    /// It failed or is at risk.
    case danger
    /// Merged, as a pull request.
    case merged

    /// What VoiceOver says of a value of the tone, after it; nil for the grey and the accent, which
    /// mean nothing of their own.
    func spokenName(locale: Locale) -> String? {
        let name: LocalizedStringResource? =
            switch self {
            case .secondary, .accent: nil
            case .success: LocalizedStringResource("success", table: "CardView", bundle: #bundle)
            case .warning: LocalizedStringResource("warning", table: "CardView", bundle: #bundle)
            case .danger: LocalizedStringResource("danger", table: "CardView", bundle: #bundle)
            case .merged: LocalizedStringResource("merged", table: "CardView", bundle: #bundle)
            }
        return name?.string(in: locale)
    }
}

/// ViewCardContent is what a view card shows: a view the agent composed from the components the
/// inspector draws its blocks with, its blocks one under the other.
public struct ViewCardContent: Sendable, Hashable {
    /// Node is one component of the view.
    public enum Node: Sendable, Hashable {
        /// A block with a title over its children.
        case section(Section)
        /// A line: an icon, a text and a value on the right.
        case row(Row)
        /// A thin bar between a label and its value.
        case progress(Progress)
        /// Children folded past the first ones, behind a line the reader opens.
        case folded(FoldedList)
        /// A state on its own, drawn as its icon.
        case status(ActivityStatus)
        /// Added and removed lines.
        case diff(Diff)
        /// A labelled figure.
        case tile(Tile)
        /// A link to a web page.
        case link(Link)
        /// Children from top to bottom.
        case stack([Node])
        /// Children side by side, in columns of one width.
        case columns(Columns)
    }

    /// Section is a block with a title over its children.
    public struct Section: Sendable, Hashable {
        /// The title; nil for a block without one.
        public var title: String?
        /// The grey text at the end of the line of the title, such as 34 / 120.
        public var trailing: String?
        /// The page about the block, which its title opens, written as a link.
        public var link: URL?
        public var children: [Node]

        public init(title: String? = nil, trailing: String? = nil, link: URL? = nil, children: [Node]) {
            self.title = title
            self.trailing = trailing
            self.link = link
            self.children = children
        }
    }

    /// Leading is what stands before the text of a row: a state or a grey symbol.
    public enum Leading: Sendable, Hashable {
        case status(ActivityStatus)
        case symbol(Symbol)
    }

    /// Row is a line: an icon, a text and a value on the right.
    public struct Row: Sendable, Hashable {
        /// The text; empty only when a code stands in for it.
        public var text: String
        /// A short identifier before the text, as the hash of a commit, in the grey mono style.
        public var code: String?
        /// Whether the text is set in the mono style, as a path or the name of a table.
        public var mono: Bool
        /// Whether the text steps back in grey, as a task not started.
        public var muted: Bool
        /// The icon before the text; nil leaves its room when another row beside it has one.
        public var leading: Leading?
        /// The value at the end of the line.
        public var value: String?
        /// The color of the value; nil keeps it grey.
        public var valueTone: ViewTone?
        /// The lines added and removed, after the value.
        public var diff: Diff?
        /// The page the text opens, written as a link.
        public var link: URL?

        public init(
            text: String, code: String? = nil, mono: Bool = false, muted: Bool = false, leading: Leading? = nil,
            value: String? = nil, valueTone: ViewTone? = nil, diff: Diff? = nil, link: URL? = nil
        ) {
            self.text = text
            self.code = code
            self.mono = mono
            self.muted = muted
            self.leading = leading
            self.value = value
            self.valueTone = valueTone
            self.diff = diff
            self.link = link
        }
    }

    /// Progress is a thin bar between a label and its value.
    public struct Progress: Sendable, Hashable {
        public var label: String
        /// How full the bar is, from 0 to 1.
        public var fraction: Double
        /// The value at the end of the line; nil writes the percentage of the fraction.
        public var value: String?
        /// The color of the bar; nil keeps the accent.
        public var tone: ViewTone?

        public init(label: String, fraction: Double, value: String? = nil, tone: ViewTone? = nil) {
            self.label = label
            self.fraction = fraction
            self.value = value
            self.tone = tone
        }
    }

    /// FoldedList shows its first children, then a grey line that unfolds the others.
    public struct FoldedList: Sendable, Hashable {
        /// How many children show while it is folded, at least one.
        public var visibleCount: Int
        /// What the line that unfolds it says; nil says how many are folded.
        public var moreLabel: String?
        public var children: [Node]

        public init(visibleCount: Int, moreLabel: String? = nil, children: [Node]) {
            self.visibleCount = visibleCount
            self.moreLabel = moreLabel
            self.children = children
        }
    }

    /// Diff is the lines a change adds and removes; a side at zero is left out.
    public struct Diff: Sendable, Hashable {
        public var added: Int
        public var removed: Int

        public init(added: Int, removed: Int) {
            self.added = added
            self.removed = removed
        }
    }

    /// Tile is a labelled figure: a grey label over the value and its unit, a thin bar under them
    /// when a fraction is given.
    public struct Tile: Sendable, Hashable {
        public var label: String
        public var value: String
        public var unit: String?
        /// How full the bar under the value is, from 0 to 1; no bar when nil.
        public var fraction: Double?

        public init(label: String, value: String, unit: String? = nil, fraction: Double? = nil) {
            self.label = label
            self.value = value
            self.unit = unit
            self.fraction = fraction
        }
    }

    /// Link is a link the view shows: its text, and the address a click opens.
    public struct Link: Sendable, Hashable {
        public var label: String
        /// The address, when a link of the agent may open it; otherwise the label shows as text.
        public var url: URL

        public init(label: String, url: URL) {
            self.label = label
            self.url = url
        }
    }

    /// Columns lays its children side by side, in columns of one width.
    public struct Columns: Sendable, Hashable {
        public var children: [Node]
        /// Whether a thin rule stands between two columns.
        public var divided: Bool

        public init(children: [Node], divided: Bool = false) {
            self.children = children
            self.divided = divided
        }
    }

    /// The blocks of the view, top to bottom.
    public var nodes: [Node]

    public init(nodes: [Node]) {
        self.nodes = nodes
    }
}

extension ViewCardContent.Node {
    /// How many folded lists the node holds, itself included, whether they show or not: a list is
    /// named by its place among them all, so folding one never renames another.
    var foldedLists: Int {
        switch self {
        case .section(let section): section.children.foldedLists
        case .folded(let list): 1 + list.children.foldedLists
        case .stack(let children): children.foldedLists
        case .columns(let columns): columns.children.foldedLists
        case .row, .progress, .status, .diff, .tile, .link: 0
        }
    }

    /// Whether the node is one line of a list, which keeps its own room above and below: lines
    /// follow one another without a gap.
    var isLine: Bool {
        switch self {
        case .row, .progress, .status, .diff, .link: true
        case .section, .folded, .stack, .columns, .tile: false
        }
    }
}

extension Sequence<ViewCardContent.Node> {
    var foldedLists: Int { reduce(0) { $0 + $1.foldedLists } }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The commands of the lines that fold or unfold the lists of a view start with it.
        public static let viewFoldPrefix = "card/view/fold/"

        /// The command of the line that folds or unfolds the folded list at index, the lists of a
        /// view counted in the order they are written, nested ones included.
        public static func viewFoldCommand(_ index: Int) -> String { viewFoldPrefix + String(index) }

        /// The body of a view card: its blocks one under the other, read as the inspector reads the
        /// blocks of the modules, on the one surface of the card. A row is a line of its icon in grey
        /// or its state, its text and its value at the end; a progress row a thin bar between its
        /// label and its value; a tile a grey label over its figure, never a box; columns share the
        /// width; a folded list shows its first children and a grey line with a chevron that runs
        /// `viewFoldCommand`, the lists whose index unfolded holds showing whole. Links are written
        /// as the links of a message. VoiceOver reads it a line at a time, each state, tone and
        /// change said in words.
        public static func viewBody(
            _ content: ViewCardContent, unfolded: Set<Int> = [], width: CGFloat, locale: Locale
        ) -> RowLayout {
            var layout = ViewLayout(unfolded: unfolded, locale: locale)
            var result = layout.children(content.nodes, width: width, gap: Spacing.s)
            result.accessibilityLabel = layout.spoken.joined(separator: "\n")
            return result
        }
    }

    extension ViewTone {
        /// The color of a text of the tone: the darker colors of text, which read on the card.
        var textColor: NativeColor {
            switch self {
            case .secondary: NativeColor(TextTone.secondary)
            case .accent: NativeColor(TextTone.accent)
            case .success: NativeColor(TextTone.success)
            case .warning: NativeColor(TextTone.attention)
            case .danger: NativeColor(TextTone.danger)
            case .merged: NativeColor(TextTone.merged)
            }
        }

        /// The color of a bar of the tone.
        var barColor: NativeColor {
            switch self {
            case .secondary: .textSecondary
            case .accent, .merged: .accent
            case .success: .success
            case .warning: .attention
            case .danger: .danger
            }
        }
    }

    /// ViewColumn is where the lines of one list place their parts: the room of the icons of its
    /// rows, and the columns of the labels and the values of its progress rows, as wide as the widest.
    struct ViewColumn {
        /// The share of the width a label or a value takes at most.
        static let share: CGFloat = 0.4

        /// Where the text of a row starts: past the icons, when a row of the list has one.
        let textLeft: CGFloat
        let labelWidth: CGFloat
        let valueWidth: CGFloat

        init(_ nodes: [ViewCardContent.Node], width: CGFloat) {
            let hasIcons = nodes.contains { node in
                if case .row(let row) = node { row.leading != nil } else { false }
            }
            textLeft = hasIcons ? IconSize.medium.slot + Spacing.xs : 0
            let cap = max(width * Self.share, 1)
            var labels: CGFloat = 0
            var values: CGFloat = 0
            for case .progress(let progress) in nodes {
                labels = max(labels, Self.natural(progress.label, cap: cap))
                values = max(values, Self.natural(progress.value ?? Format.percent(1), cap: cap))
            }
            labelWidth = labels
            valueWidth = min(max(values, Size.valueColumn), cap)
        }

        /// The width a text of a line takes, cap at most.
        private static func natural(_ string: String, cap: CGFloat) -> CGFloat {
            TextBlock(NativeText.label(string, style: .text), width: cap, maximumLines: 1, selectable: false).usedWidth
        }
    }

    extension ViewCardContent.Leading {
        /// The state the leading draws, nil for a symbol.
        var state: ActivityStatus? {
            if case .status(let status) = self { status } else { nil }
        }
    }
#endif
