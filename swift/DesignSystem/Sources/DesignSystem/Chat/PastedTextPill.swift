import SwiftUI

/// A long text the user pasted, shown as a pill rather than in full: "Pasted text · 240 lines".
/// In the composer, it carries a button that takes the text out of the message.
public struct PastedTextPill: View {
    let lineCount: Int
    let help: String?
    let action: (() -> Void)?
    let onRemove: (() -> Void)?
    @Environment(\.theme) private var theme
    @Environment(\.locale) private var locale

    /// The pill of a pasted text of the given number of lines; the action opens it, and help says
    /// how. With onRemove, a button after the title takes the text away.
    public init(
        lineCount: Int, help: String? = nil, onRemove: (() -> Void)? = nil, action: (() -> Void)? = nil
    ) {
        self.lineCount = lineCount
        self.help = help
        self.onRemove = onRemove
        self.action = action
    }

    public var body: some View {
        HStack(spacing: Spacing.xxs) {
            Button {
                action?()
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(.document)
                        .iconSize(.medium)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityHidden(true)
                    Text(Self.title(lineCount: lineCount, locale: locale)).textStyle(
                        .heading, tone: .primary, weight: .regular)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(action == nil)
            .modifier(PillHelp(help: help))
            if let onRemove {
                PlainIconButton(
                    .close, help: String(localized: "Remove the pasted text", bundle: #bundle), size: .small,
                    action: onRemove)
            }
        }
        .padding(.vertical, Spacing.xs)
        .padding(.leading, Spacing.sm)
        .padding(.trailing, onRemove == nil ? Spacing.sm : Spacing.xxs)
        .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.well))
    }

    /// The title of the pill of a pasted text of lineCount lines, in the language of locale: the
    /// one every view of a pasted text writes, "Pasted text · 3 lines".
    public nonisolated static func title(lineCount: Int, locale: Locale = .current) -> String {
        LocalizedStringResource("Pasted text · \(lineCount) lines", bundle: #bundle).string(in: locale)
    }
}

/// PillHelp gives the pill its tooltip and its accessibility hint, only when it has a help.
private struct PillHelp: ViewModifier {
    let help: String?

    func body(content: Content) -> some View {
        if let help {
            content.help(help).accessibilityHint(help)
        } else {
            content
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    VStack(spacing: Spacing.s) {
        PastedTextPill(lineCount: 240)
        PastedTextPill(lineCount: 240, help: "Expand", onRemove: {}, action: {})
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    VStack(spacing: Spacing.s) {
        PastedTextPill(lineCount: 240)
        PastedTextPill(lineCount: 240, help: "Expand", onRemove: {}, action: {})
    }
    .previewSurface(.dark)
}
// swiftlint:enable design_system_text
