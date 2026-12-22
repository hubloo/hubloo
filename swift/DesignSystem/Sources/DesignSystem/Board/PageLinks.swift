import SwiftUI

/// LinkChip is a small grey chip after a text of a page: the symbol and the name of a thing, which a
/// click opens. A long name is cut in its middle.
public struct LinkChip: View {
    let title: String
    let symbol: Symbol
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The chip of the thing named title, which action opens.
    public init(_ title: String, symbol: Symbol, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xxs) {
                Image(symbol).iconSize(.small).foregroundStyle(theme.textSecondary).accessibilityHidden(true)
                Text(title).textStyle(.subtitle, tone: .primary).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxxs)
            .background(
                isHovered ? theme.surfaceSecondaryHover : theme.surfaceSecondary,
                in: .rect(cornerRadius: Radius.tight)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .help(title)
    }
}

/// LinkRow is a link of a page on a line of its own: its symbol, its title, a grey detail and the arrow
/// of what opens outside the app, on a light fill under the pointer.
public struct LinkRow: View {
    let title: String
    let symbol: Symbol
    let detail: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The link of the given title and detail, which action opens.
    public init(_ title: String, symbol: Symbol, detail: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xxs) {
                // On the edge of the page, its title under the text of the lists above it.
                Image(symbol)
                    .iconSize(.medium)
                    .frame(width: IconSize.medium.slot, alignment: .leading)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                HStack(spacing: Spacing.xs) {
                    Text(title).textStyle(.text).lineLimit(1)
                    Text(detail).textStyle(.text, tone: .secondary).lineLimit(1).layoutPriority(1)
                    Image(.externalLink)
                        .iconSize(.small)
                        .imageScale(.small)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxxs)
            .background(isHovered ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.tight))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .padding(.horizontal, -Spacing.xs)
        .padding(.vertical, -Spacing.xxxs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
    }
}

/// LinkText is a link to a thing of the app with what there is to say of it: its title over a grey line,
/// on a light fill under the pointer. A long text goes to the line.
public struct LinkText: View {
    let title: String
    let detail: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The link of the given title, which action opens, over detail; an empty detail shows no line.
    public init(_ title: String, detail: String, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Spacing.xxxs) {
                Text(title).textStyle(.text, tone: .primary, weight: .medium)
                if !detail.isEmpty { Text(detail).textStyle(.text, tone: .secondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxxs)
            .background(isHovered ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.tight))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .padding(.horizontal, -Spacing.xs)
        .padding(.vertical, -Spacing.xxxs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
    }
}

/// LinkHeading is the title of a section of a page that opens a page of its own: the title, then a
/// chevron, on a light fill under the pointer.
public struct LinkHeading: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The heading of the given title, whose page action opens.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xxs) {
                Text(title).textStyle(.text, tone: .primary, weight: .semibold)
                Image(.chevronRight)
                    .iconSize(.small)
                    .imageScale(.small)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxxs)
            .background(isHovered ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.tight))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        // The title, not its padding, stands on the edge of the page.
        .padding(.horizontal, -Spacing.xs)
        .accessibilityAddTraits(.isHeader)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct PageLinksPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            LinkHeading("Brief") {}
            LinkChip("Route tests.txt", symbol: .fileText) {}
            LinkRow("Share a ride", symbol: .pullRequest, detail: "api #415") {}
            LinkText("Rotate the keys", detail: "The new key is missing.") {}
        }
    }
}

#Preview("Light") { PageLinksPreview().previewSurface(.light, width: Size.chatMinimum) }

#Preview("Dark") { PageLinksPreview().previewSurface(.dark, width: Size.chatMinimum) }
// swiftlint:enable design_system_text
