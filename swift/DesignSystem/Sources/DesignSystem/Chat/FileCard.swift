import SwiftUI

/// The card of a file the agent created or changed: a header with a chevron, the path and the size
/// of the change, and below it the unified diff. The diff is folded until the header is clicked,
/// and a long diff shows its first lines until "Afficher les N lignes", then "Réduire", under a
/// grey chevron. Both open at once: nothing slides open.
public struct FileCard: View {
    let file: FileDiff
    @State private var isExpanded: Bool
    @State private var showsAllLines = false
    @Environment(\.theme) private var theme

    /// The lines an unfolded diff shows before "Afficher les N lignes".
    nonisolated static let visibleLineCount = 20

    /// The card of a file whose diff is already parsed, folded unless asked otherwise.
    public init(_ file: FileDiff, isExpanded: Bool = false) {
        self.file = file
        _isExpanded = State(initialValue: isExpanded)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                diff
            }
        }
        .padding(Spacing.inset)
        .surface(.group)
    }

    private var diff: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(file.lines.prefix(Self.shownLineCount(file.lines.count, showsAll: showsAllLines))) { line in
                DiffLineView(line: line)
            }
            if file.lines.count > Self.visibleLineCount {
                FoldFooter(
                    title: ContentFold.title(lineCount: file.lines.count, isExpanded: showsAllLines),
                    isExpanded: showsAllLines
                ) { showsAllLines.toggle() }
                .padding(.horizontal, Spacing.m)
                .padding(.top, Spacing.xxxs)
            }
        }
        .padding(.vertical, Spacing.xs)
        .surface(.well)
        .clipShape(.rect(cornerRadius: Radius.well))
    }

    private var header: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: Spacing.s) {
                Image(.chevronDown)
                    .iconSize(.small)
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
                    .foregroundStyle(theme.textSecondary)
                Image(.document)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                Text(file.path).textStyle(.mono).lineLimit(1).truncationMode(.head)
                if let tag = file.tag {
                    Text(tag)
                        .textStyle(.subtitle)
                        .padding(.horizontal, Spacing.xs)
                        .background(theme.fill, in: .rect(cornerRadius: Radius.tight))
                }
                Spacer(minLength: Spacing.s)
                DiffStats(added: file.counts.added, removed: file.counts.removed)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            AccessibilityText.file(
                path: file.path, tag: file.tag, added: file.counts.added, removed: file.counts.removed)
        )
        .accessibilityValue(AccessibilityText.expanded(isExpanded))
    }

    /// The number of lines drawn: all of them once asked, the first ones otherwise.
    nonisolated static func shownLineCount(_ count: Int, showsAll: Bool) -> Int {
        showsAll ? count : min(count, visibleLineCount)
    }
}

/// A line of a diff: its number in the gutter, its sign, its text, on the background of its kind.
struct DiffLineView: View {
    let line: DiffLine
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s) {
            if line.kind == .hunk {
                Text(line.text).textStyle(.mono, tone: .secondary)
            } else {
                Text(line.number.map(String.init) ?? "")
                    .textStyle(.mono, tone: .secondary)
                    .frame(minWidth: Size.gutter, alignment: .trailing)
                Text(sign + line.text).textStyle(.mono)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.hairline)
        .background(background)
    }

    private var sign: String {
        switch line.kind {
        case .addition: "+ "
        case .removal: "\(Format.minus) "
        case .context, .hunk: "  "
        }
    }

    private var background: Color {
        switch line.kind {
        case .addition: theme.additionBackground
        case .removal: theme.removalBackground
        case .context, .hunk: .clear
        }
    }
}

private let previewFile = FileDiff(
    path: "src/middleware/auth.ts",
    unified: """
        @@ -10,4 +10,6 @@
         import { verify } from "../lib/jwt"
        -const token = req.headers.auth
        +export function requireAuth(req, res, next) {
        +  const token = bearer(req)
        +  if (!token) return res.status(401).end()
         next()
        """)

private let previewNewFile = FileDiff(
    path: "src/routes/users.ts", unified: "@@ -0,0 +1 @@\n+import { requireAuth } from \"../middleware/auth\"",
    tag: "nouveau")

private struct FileCardPreview: View {
    var body: some View {
        VStack(spacing: Spacing.m) {
            FileCard(previewFile, isExpanded: true)
            FileCard(previewNewFile)
        }
    }
}

#Preview("Light") { FileCardPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { FileCardPreview().previewSurface(.dark, width: Size.chat) }
