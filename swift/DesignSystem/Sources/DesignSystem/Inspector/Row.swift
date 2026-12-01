import SwiftUI

/// A row of the inspector: an icon, a text, and a grey value pushed to the right.
public struct Row<Leading: View, Trailing: View>: View {
    let title: String
    let mono: Bool
    let code: String?
    let muted: Bool
    let leading: Leading
    let trailing: Trailing

    /// A row with any leading view (an icon, a status, a spinner) and any trailing view. A code, such
    /// as the hash of a commit, goes before the title in the grey mono style; a muted row steps
    /// back in the secondary color, such as a task done.
    public init(
        _ title: String, code: String? = nil, mono: Bool = false, muted: Bool = false,
        @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.code = code
        self.mono = mono
        self.muted = muted
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            leading
                .frame(width: IconSize.medium.points)
            if let code {
                Text(code)
                    .textStyle(.mono, tone: .secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(title)
                .textStyle(mono ? .mono : .heading, tone: muted ? .secondary : .primary, weight: mono ? nil : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Spacing.s)
            trailing
                .textStyle(.subtitle)
                .layoutPriority(1)
        }
        .padding(.vertical, Spacing.inset)
        .accessibilityElement(children: .combine)
    }
}

/// The SF Symbol at the start of a row, grey unless tinted.
public struct RowIcon: View {
    let symbol: Symbol?
    let tint: Color?
    @Environment(\.theme) private var theme

    /// The given symbol, or an empty space of the same width so the texts stay aligned; the tint is
    /// a color of the theme, such as the state of a pull request.
    public init(_ symbol: Symbol?, tint: Color? = nil) {
        self.symbol = symbol
        self.tint = tint
    }

    public var body: some View {
        if let symbol {
            Image(symbol)
                .iconSize(.medium)
                .foregroundStyle(tint ?? theme.textSecondary)
                .accessibilityHidden(true)
        }
    }
}

extension Row where Leading == RowIcon, Trailing == Text? {
    /// A row with a grey symbol and a grey value, both optional.
    public init(_ title: String, symbol: Symbol? = nil, value: String? = nil, mono: Bool = false) {
        self.init(title, mono: mono) {
            RowIcon(symbol)
        } trailing: {
            value.map { Text($0) }
        }
    }
}

extension Row where Trailing == Text? {
    /// A row with any leading view, a status for instance, and a grey value.
    public init(
        _ title: String, code: String? = nil, value: String? = nil, mono: Bool = false, muted: Bool = false,
        @ViewBuilder leading: () -> Leading
    ) {
        self.init(title, code: code, mono: mono, muted: muted, leading: leading) {
            value.map { Text($0) }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct RowPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Row("feat/auth-middleware", symbol: .branch, value: "↑3", mono: true)
            Row("auth", mono: true) {
                RowIcon(.worktree)
            } trailing: {
                DiffStats(added: 48, removed: 24)
            }
            Row("build", value: "1 min") { StatusIcon(.working, size: .medium) }
            Row("e2e", value: "2 min") { StatusIcon(.failed, size: .medium) }
            Row("6 checks passed") { StatusIcon(.done, size: .medium) }
            Row("Plug in the middleware", code: "a1b2c3d", value: "2m") { RowIcon(.commit) }
            Row("Read the current auth", muted: true) { StatusIcon(.taskDone, size: .medium) }
        }
    }
}

#Preview("Light") { RowPreview().previewSurface(.light) }

#Preview("Dark") { RowPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
