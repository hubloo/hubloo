import SwiftUI

/// EmptyListHint is the one discreet line a list of the sidebar shows while it has nothing: a grey
/// symbol, a short sentence that says how to fill it, and the shortcut that does.
public struct EmptyListHint: View {
    let symbol: Symbol
    let message: String
    let shortcut: String?
    @Environment(\.theme) private var theme

    /// EmptyListHint shows message after symbol, then shortcut when one is given.
    public init(_ message: String, symbol: Symbol, shortcut: String? = nil) {
        self.message = message
        self.symbol = symbol
        self.shortcut = shortcut
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Image(symbol)
                .iconSlot(.small)
                .foregroundStyle(theme.textSecondary)
            Text(message)
                .textStyle(.subtitle)
                .fixedSize(horizontal: false, vertical: true)
            if let shortcut {
                Spacer(minLength: Spacing.xxs)
                Text(shortcut)
                    .textStyle(.subtitle, tone: .secondary, weight: .medium)
                    .padding(.horizontal, Spacing.xxs)
                    .padding(.vertical, Spacing.hairline)
                    .background(theme.fill, in: .rect(cornerRadius: Radius.tight))
            }
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct EmptyListHintPreview: View {
    var body: some View {
        VStack(spacing: Spacing.xxs) {
            EmptyListHint("No session — start a new one", symbol: .inProgress, shortcut: "⌘N")
            EmptyListHint("No results", symbol: .search)
        }
    }
}

#Preview("Light") { EmptyListHintPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { EmptyListHintPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
