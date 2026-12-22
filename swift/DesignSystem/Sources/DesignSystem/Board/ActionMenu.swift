import SwiftUI

/// ActionMenu is the filled button of the main action of a page when there are a few ways to do it: a
/// click opens the menu of them. While the one chosen runs, a spinner takes the place of the label and
/// the button no longer answers.
public struct ActionMenu<Content: View>: View {
    let title: String
    let isRunning: Bool
    let content: (@escaping () -> Void) -> Content
    @State private var isPresented = false
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The button of the given title. content draws the entries of its menu, given what closes it.
    public init(
        _ title: String, isRunning: Bool = false,
        @ViewBuilder content: @escaping (_ close: @escaping () -> Void) -> Content
    ) {
        self.title = title
        self.isRunning = isRunning
        self.content = content
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: Spacing.xxs) {
                Text(title).textStyle(.heading, tone: .inverse).lineLimit(1)
                Image(.chevronDown)
                    .iconSize(.small)
                    .imageScale(.small)
                    .foregroundStyle(TextTone.inverse.color(in: theme))
                    .accessibilityHidden(true)
            }
            .opacity(isRunning ? 0 : 1)
            .overlay {
                if isRunning { Spinner(size: .small, tint: TextTone.inverse.color(in: theme)) }
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.sm)
            .background(
                (isHovered || isPresented) && !isRunning ? theme.textPrimaryHover : theme.textPrimary, in: .capsule
            )
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .disabled(isRunning)
        .accessibilityLabel(title)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            MenuPanel { content { isPresented = false } }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct ActionMenuPreview: View {
    var body: some View {
        HStack(spacing: Spacing.s) {
            ActionMenu("Start the execution") { _ in MenuItem("In a chat") {} }
            ActionMenu("Start the execution", isRunning: true) { _ in MenuItem("In a chat") {} }
        }
    }
}

#Preview("Light") { ActionMenuPreview().previewSurface(.light) }

#Preview("Dark") { ActionMenuPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
