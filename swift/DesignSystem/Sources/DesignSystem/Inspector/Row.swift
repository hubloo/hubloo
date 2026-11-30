import SwiftUI

/// A row of the inspector: an icon, a text, and a grey value pushed to the right.
public struct Row<Leading: View, Trailing: View>: View {
    let title: String
    let mono: Bool
    let leading: Leading
    let trailing: Trailing

    /// A row with any leading view (an icon, a status, a spinner) and any trailing view.
    public init(
        _ title: String, mono: Bool = false, @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.mono = mono
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            leading
                .frame(width: IconSize.medium.points)
            Text(title)
                .textStyle(mono ? .mono : .heading, tone: .primary, weight: mono ? nil : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Spacing.s)
            trailing
                .textStyle(.subtitle)
                .layoutPriority(1)
        }
        .padding(.vertical, Spacing.inset)
    }
}

/// The grey SF Symbol at the start of a row.
public struct RowIcon: View {
    let symbol: Symbol?
    @Environment(\.theme) private var theme

    /// The given symbol, or an empty space of the same width so the texts stay aligned.
    public init(_ symbol: Symbol?) {
        self.symbol = symbol
    }

    public var body: some View {
        if let symbol {
            Image(symbol)
                .iconSize(.medium)
                .foregroundStyle(theme.textSecondary)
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
    public init(_ title: String, value: String? = nil, mono: Bool = false, @ViewBuilder leading: () -> Leading) {
        self.init(title, mono: mono, leading: leading) {
            value.map { Text($0) }
        }
    }
}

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
            Row("6 vérifications réussies") { StatusIcon(.done, size: .medium) }
        }
    }
}

#Preview("Light") { RowPreview().previewSurface(.light) }

#Preview("Dark") { RowPreview().previewSurface(.dark) }
