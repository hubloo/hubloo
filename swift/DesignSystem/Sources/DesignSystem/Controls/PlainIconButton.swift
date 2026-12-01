import SwiftUI

/// A small icon button without a background: grey, with a light fill under the pointer. The "+"
/// of the sidebar, the "↗" of a block.
public struct PlainIconButton: View {
    let symbol: Symbol
    let help: String
    let size: IconSize
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// A button with the given symbol; the help is its tooltip and its accessibility label.
    public init(_ symbol: Symbol, help: String, size: IconSize = .medium, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(symbol)
                .iconSize(size)
                .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                .frame(width: side, height: side)
                .background(isHovered ? theme.fill : .clear, in: .rect(cornerRadius: Radius.tight))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .help(help)
        .accessibilityLabel(help)
    }

    private var side: CGFloat {
        size == .small ? Size.smallControl : Size.iconButton
    }
}

/// The "↗" that opens a page outside the app: a pull request, a run of the CI.
public struct ExternalLinkButton: View {
    private let target: Target
    @Environment(\.openURL) private var openURL

    private enum Target {
        case url(URL)
        case action(() -> Void)
    }

    /// A link that opens the given address.
    public init(url: URL) {
        target = .url(url)
    }

    /// A link that runs the given action.
    public init(action: @escaping () -> Void) {
        target = .action(action)
    }

    public var body: some View {
        PlainIconButton(.externalLink, help: String(localized: "Open link", bundle: #bundle), size: .small) {
            switch target {
            case .url(let url): openURL(url)
            case .action(let action): action()
            }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    HStack(spacing: Spacing.l) {
        PlainIconButton(.plus, help: "New session (⌘N)") {}
        ExternalLinkButton {}
    }
    .previewSurface(.light, on: .background)
}

#Preview("Dark") {
    HStack(spacing: Spacing.l) {
        PlainIconButton(.plus, help: "New session (⌘N)") {}
        ExternalLinkButton {}
    }
    .previewSurface(.dark, on: .background)
}
// swiftlint:enable design_system_text
