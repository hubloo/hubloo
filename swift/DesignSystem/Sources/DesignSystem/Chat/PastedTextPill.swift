import SwiftUI

/// A long text the user pasted, shown as a pill rather than in full: "Texte collé · 240 lignes".
/// In the composer, it carries a button that takes the text out of the message.
public struct PastedTextPill: View {
    let lineCount: Int
    let help: String?
    let action: (() -> Void)?
    let onRemove: (() -> Void)?
    @Environment(\.theme) private var theme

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
                    Text(Self.title(lineCount: lineCount)).textStyle(.heading, tone: .primary, weight: .regular)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(action == nil)
            .modifier(PillHelp(help: help))
            if let onRemove {
                PlainIconButton(.close, help: "Retirer le texte collé", size: .small, action: onRemove)
            }
        }
        .padding(.vertical, Spacing.xs)
        .padding(.leading, Spacing.sm)
        .padding(.trailing, onRemove == nil ? Spacing.sm : Spacing.xxs)
        .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.well))
    }

    /// The title of the pill of a pasted text of lineCount lines.
    public static func title(lineCount: Int) -> String {
        "Texte collé · \(Format.lines(lineCount))"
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

#Preview("Light") {
    VStack(spacing: Spacing.s) {
        PastedTextPill(lineCount: 240)
        PastedTextPill(lineCount: 240, help: "Déplier", onRemove: {}, action: {})
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    VStack(spacing: Spacing.s) {
        PastedTextPill(lineCount: 240)
        PastedTextPill(lineCount: 240, help: "Déplier", onRemove: {}, action: {})
    }
    .previewSurface(.dark)
}
