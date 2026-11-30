import SwiftUI

/// The kinds of small actions of the agent, each drawn with its symbol.
public enum ToolKind: CaseIterable, Sendable, Hashable {
    /// A file read.
    case read
    /// An image looked at.
    case image
    /// A search in the files.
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

    /// The symbol of the kind.
    public var symbol: Symbol {
        switch self {
        case .read: .read
        case .image: .photo
        case .search, .webSearch: .search
        case .files: .folder
        case .command: .terminal
        case .webFetch: .globe
        case .mcp: .plug
        case .skill: .book
        case .other: .tool
        }
    }
}

/// The outcome of a small action of the agent.
public enum ToolResult: Sendable, Hashable {
    /// Still running: a spinner after the label.
    case running
    /// Succeeded: a green check after the label.
    case succeeded
    /// Failed: only the icon of the chip turns red.
    case failed
}

/// What a chip says: the icon of its kind, a grey verb, the subject in the primary color, a grey
/// count.
public struct ToolChipContent: Hashable, Sendable {
    /// The kind of action, which gives the icon.
    public var kind: ToolKind
    /// The grey verb before the subject: "Lu".
    public var verb: String?
    /// What the action is about: a file, a pattern, a command, a site.
    public var subject: String
    /// The grey count after the subject: "· 14".
    public var count: String?
    /// Whether the subject is code, set in the monospaced style.
    public var mono: Bool
    /// The outcome, when the action reports one.
    public var result: ToolResult?

    /// The content of a chip.
    public init(
        kind: ToolKind, verb: String? = nil, subject: String, count: String? = nil, mono: Bool = false,
        result: ToolResult? = nil
    ) {
        self.kind = kind
        self.verb = verb
        self.subject = subject
        self.count = count
        self.mono = mono
        self.result = result
    }
}

/// A chip for a small action of the agent. A click toggles its detail below the row; an open chip,
/// like a hovered one, takes the stronger grey of the fill. No border, no ring.
public struct ToolChip: View {
    let content: ToolChipContent
    let isOpen: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// A chip of the given content.
    public init(_ content: ToolChipContent, isOpen: Bool = false, action: @escaping () -> Void) {
        self.content = content
        self.isOpen = isOpen
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(content.kind.symbol)
                    .iconSize(.medium)
                    .foregroundStyle(content.result == .failed ? theme.danger : theme.textSecondary)
                label
                trailingResult
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.sm)
            .background(isOpen || isHovered ? theme.fill : theme.surfaceSecondary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private var label: some View {
        HStack(spacing: Spacing.xxs) {
            if let verb = content.verb {
                Text(verb).textStyle(.heading, tone: .secondary, weight: .regular)
            }
            Text(content.subject)
                .textStyle(content.mono ? .mono : .heading, tone: .primary, weight: .medium)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: Size.chipSubject, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let count = content.count {
                Text("· \(count)").textStyle(.heading, tone: .secondary, weight: .regular)
            }
        }
    }

    @ViewBuilder private var trailingResult: some View {
        switch content.result {
        case .running: Spinner()
        case .succeeded: StatusIcon(.done, size: .medium)
        case .failed, nil: EmptyView()
        }
    }
}

private struct ToolChipPreview: View {
    var body: some View {
        FlowLayout {
            ToolChip(ToolChipContent(kind: .read, verb: "Lu", subject: "4 fichiers")) {}
            ToolChip(ToolChipContent(kind: .search, subject: "authenticate", count: "14", mono: true), isOpen: true) {}
            ToolChip(ToolChipContent(kind: .command, subject: "npm run build", mono: true, result: .succeeded)) {}
            ToolChip(ToolChipContent(kind: .command, subject: "npm test", mono: true, result: .failed)) {}
            ToolChip(ToolChipContent(kind: .command, subject: "npm run e2e", mono: true, result: .running)) {}
            ToolChip(ToolChipContent(kind: .webFetch, subject: "expressjs.com")) {}
        }
    }
}

#Preview("Light") { ToolChipPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { ToolChipPreview().previewSurface(.dark, width: Size.chat) }
