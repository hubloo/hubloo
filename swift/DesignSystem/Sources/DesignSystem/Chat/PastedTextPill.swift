import SwiftUI

/// A long text the user pasted, shown as a pill rather than in full: "Texte collé · 240 lignes".
public struct PastedTextPill: View {
    let lineCount: Int
    let action: (() -> Void)?
    @Environment(\.theme) private var theme

    /// The pill of a pasted text of the given number of lines; the action opens it.
    public init(lineCount: Int, action: (() -> Void)? = nil) {
        self.lineCount = lineCount
        self.action = action
    }

    public var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: Spacing.xs) {
                Image(.document)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                Text("Texte collé · \(Format.lines(lineCount))").textStyle(.heading, tone: .primary, weight: .regular)
            }
            .padding(.vertical, Spacing.xs)
            .padding(.horizontal, Spacing.sm)
            .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.well))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }
}

#Preview("Light") { PastedTextPill(lineCount: 240).previewSurface(.light) }

#Preview("Dark") { PastedTextPill(lineCount: 240).previewSurface(.dark) }
