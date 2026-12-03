import SwiftUI

/// The kinds of small actions of the agent, each drawn with its symbol.
public enum ToolKind: CaseIterable, Sendable, Hashable {
    /// A file read.
    case read
    /// An image looked at.
    case image
    /// A search in the content of the files.
    case search
    /// Files listed by a pattern.
    case files
    /// A command run in the terminal.
    case command
    /// A search on the web: the query.
    case webSearch
    /// A page fetched from the web: the site.
    case webFetch
    /// A tool of an MCP server.
    case mcp
    /// A skill.
    case skill
    /// Any other tool.
    case other

    /// The symbol of the kind, which says what the action does.
    public var symbol: Symbol {
        switch self {
        case .read: .fileText
        case .image: .photo
        case .search: .searchText
        case .files: .folder
        case .command: .terminal
        case .webSearch: .search
        case .webFetch: .globe
        case .mcp: .plug
        case .skill: .book
        case .other: .tool
        }
    }
}

/// The outcome of a small action of the agent. A success shows nothing: the line stays grey, so a
/// failure is the one color of a block of tools.
public enum ToolResult: Sendable, Hashable {
    /// Still running: a spinner after the label.
    case running
    /// Failed: a red cross after the label.
    case failed
}

/// What a tool row says, all of it grey, so the text of the agent stands apart: the icon of its
/// kind, a verb, the subject, a count.
public struct ToolRowContent: Hashable, Sendable {
    /// The kind of action, which gives the icon.
    public var kind: ToolKind
    /// The grey word before the subject: "Skill".
    public var verb: String?
    /// What the action is about: a file, a pattern, a command, a site.
    public var subject: String
    /// The grey count after the subject: "· 14".
    public var count: String?
    /// Whether the subject is code, set in the monospaced style.
    public var mono: Bool
    /// The outcome, when the action reports one.
    public var result: ToolResult?
    /// How long the action has run, which the conversation writes after its spinner while it runs.
    public var clock: RunningClock?

    /// The content of a tool row.
    public init(
        kind: ToolKind, verb: String? = nil, subject: String, count: String? = nil, mono: Bool = false,
        result: ToolResult? = nil, clock: RunningClock? = nil
    ) {
        self.kind = kind
        self.verb = verb
        self.subject = subject
        self.count = count
        self.mono = mono
        self.result = result
        self.clock = clock
    }
}

/// ToolFold is the line that ends a long block of tool lines: how many it folds away, with the
/// action among them still running or failed, or, once unfolded, the line that folds them back.
public struct ToolFold: Sendable, Hashable {
    /// What the line says: "5 more actions", or "Show less" once unfolded.
    public var label: String
    /// Whether every line of the block shows.
    public var isUnfolded: Bool
    /// The subject of the action folded away the line names: the one running.
    public var subject: String?
    /// Whether the subject is code, set in the monospaced style.
    public var mono: Bool
    /// The outcome of the actions folded away, when one runs or failed.
    public var result: ToolResult?

    /// A fold line saying label, naming an action folded away and its outcome when given.
    public init(
        label: String, isUnfolded: Bool, subject: String? = nil, mono: Bool = false, result: ToolResult? = nil
    ) {
        self.label = label
        self.isUnfolded = isUnfolded
        self.subject = subject
        self.mono = mono
        self.result = result
    }
}

/// A small action of the agent on a line of its own, its detail under it while it is open. A click
/// toggles the detail at once, with no animation; an open line, like a hovered one, takes the light
/// fill. The line is grey: only the status after the label has a color.
public struct ToolRow<Detail: View>: View {
    let content: ToolRowContent
    let isOpen: Bool
    let action: () -> Void
    let detail: Detail
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// A line of the given content, open or not, calling action on a click, with the detail it shows
    /// while open.
    public init(
        _ content: ToolRowContent, isOpen: Bool = false, action: @escaping () -> Void,
        @ViewBuilder detail: () -> Detail
    ) {
        self.content = content
        self.isOpen = isOpen
        self.action = action
        self.detail = detail()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxxs) {
            Button(action: action) {
                HStack(spacing: Spacing.xs) {
                    Image(content.kind.symbol)
                        .iconSlot(.medium)
                        .foregroundStyle(theme.textSecondary)
                    label
                    trailingResult
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Spacing.xxs)
                .padding(.horizontal, Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isOpen || isHovered ? theme.fill : .clear, in: .rect(cornerRadius: Radius.tight))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(Motion.quick) { isHovered = hovering }
            }
            .accessibilityLabel(AccessibilityText.tool(content))
            .accessibilityValue(Detail.self == EmptyView.self ? "" : AccessibilityText.expanded(isOpen))
            .accessibilityAddTraits(isOpen ? .isSelected : [])
            if isOpen {
                detail
            }
        }
    }

    private var label: some View {
        HStack(spacing: Spacing.xxs) {
            if let verb = content.verb {
                Text(verb).textStyle(.heading, tone: .secondary, weight: .regular)
            }
            Text(content.subject)
                .textStyle(content.mono ? .mono : .heading, tone: .secondary, weight: .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            if let count = content.count {
                Text(verbatim: "· \(count)").textStyle(.heading, tone: .secondary, weight: .regular)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder private var trailingResult: some View {
        switch content.result {
        case .running: Spinner()
        case .failed: StatusIcon(.failed, size: .medium)
        case nil: EmptyView()
        }
    }
}

extension ToolRow where Detail == EmptyView {
    /// A line with nothing to open.
    public init(_ content: ToolRowContent, isOpen: Bool = false, action: @escaping () -> Void) {
        self.init(content, isOpen: isOpen, action: action) { EmptyView() }
    }
}

private struct ToolRowPreview: View {
    @State private var openID: Int? = 2

    private let rows = [
        ToolRowContent(kind: .read, subject: "4 files read"),
        ToolRowContent(kind: .search, subject: "authenticate", count: "14", mono: true),
        ToolRowContent(kind: .command, subject: "npm run build", mono: true),
        ToolRowContent(kind: .command, subject: "npm test", mono: true, result: .failed),
        ToolRowContent(kind: .command, subject: "npm run e2e", mono: true, result: .running),
        ToolRowContent(kind: .webFetch, subject: "expressjs.com"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxxs) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                ToolRow(row, isOpen: openID == index) {
                    openID = openID == index ? nil : index
                } detail: {
                    ChipDetail {
                        DetailLine("src/routes/users.ts", symbol: .fileText, value: "88 lines")
                    }
                }
            }
        }
    }
}

#Preview("Light") { ToolRowPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { ToolRowPreview().previewSurface(.dark, width: Size.chat) }
