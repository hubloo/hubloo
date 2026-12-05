import SwiftUI

/// LocationButton is a part of the "Machine ⌄ / Dossier ⌄" line of a new session: a grey symbol, a
/// name, the badge of its state when it has one, and a chevron, without a background until the
/// pointer is over it.
public struct LocationButton: View {
    let symbol: Symbol
    let title: String
    let help: String
    let badge: StateBadge?
    let isAccented: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// LocationButton shows title after a symbol, and runs action; help is its tooltip, badge the
    /// state of what it names. An accented button draws its symbol in the accent, for a place apart
    /// from the folder of the user.
    public init(
        _ title: String, symbol: Symbol, help: String, badge: StateBadge? = nil, isAccented: Bool = false,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.title = title
        self.help = help
        self.badge = badge
        self.isAccented = isAccented
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(symbol)
                    .iconSize(.medium)
                    .foregroundStyle(isAccented ? theme.accent : theme.textSecondary)
                Text(title)
                    .textStyle(.heading, tone: .primary, weight: .regular)
                    .lineLimit(1)
                if let badge {
                    badge.image(tint: theme.textSecondary, size: .small)
                }
                Image(.chevronDown)
                    .iconSize(.small)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.s)
            .background(isHovered ? theme.surfaceSecondary : .clear, in: .rect(cornerRadius: Radius.small))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .help(help)
    }
}

/// LocationSeparator is the grey slash between the machine and the folder of a new session.
public struct LocationSeparator: View {
    /// LocationSeparator draws the slash.
    public init() {}

    public var body: some View {
        Text(verbatim: "/")
            .textStyle(.heading, tone: .secondary, weight: .regular)
            .accessibilityHidden(true)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct LocationPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.xxs) {
                LocationButton("MacBook Pro", symbol: .laptop, help: "Machine") {}
                LocationSeparator()
                LocationButton("api", symbol: .folder, help: "Folder") {}
            }
            HStack(spacing: Spacing.xxs) {
                LocationButton(
                    "Mac mini", symbol: .laptop, help: "Machine",
                    badge: StateBadge(.offline, label: "Offline")
                ) {}
                LocationSeparator()
                LocationButton("Folder", symbol: .folder, help: "Folder") {}
                LocationSeparator()
                LocationButton("New branch", symbol: .branch, help: "Where", isAccented: true) {}
            }
        }
    }
}

#Preview("Light") { LocationPreview().previewSurface(.light) }

#Preview("Dark") { LocationPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
