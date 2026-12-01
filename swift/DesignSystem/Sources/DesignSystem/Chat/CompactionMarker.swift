import SwiftUI

/// The mark across the conversation where the agent compacted it: a hairline on each side of its
/// title. The messages above stay to read; a click opens under the mark the summary the agent reads
/// in their place. A mark without a summary has nothing to open.
public struct CompactionMarker<Summary: View>: View {
    let title: String
    let isOpen: Bool
    let hasSummary: Bool
    let action: () -> Void
    let summary: Summary
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// A mark of the given title, open or not, calling action on a click, with the summary it shows
    /// while open; hasSummary false leaves it closed and still.
    public init(
        _ title: String, isOpen: Bool, hasSummary: Bool = true, action: @escaping () -> Void,
        @ViewBuilder summary: () -> Summary
    ) {
        self.title = title
        self.isOpen = isOpen && hasSummary
        self.hasSummary = hasSummary
        self.action = action
        self.summary = summary()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Button(action: action) {
                HStack(spacing: Spacing.s) {
                    rule
                    HStack(spacing: Spacing.xxs) {
                        Image(.compacted).iconSize(.small).accessibilityHidden(true)
                        Text(title).textStyle(.subtitle, tone: isHovered ? .primary : .secondary)
                        if hasSummary {
                            Image(isOpen ? .chevronUp : .chevronDown).iconSize(.small).accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                    .fixedSize()
                    rule
                }
                .padding(.vertical, Spacing.xxs)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!hasSummary)
            .onHover { hovering in
                withAnimation(Motion.quick) { isHovered = hovering && hasSummary }
            }
            .accessibilityLabel(title)
            .accessibilityValue(hasSummary ? AccessibilityText.expanded(isOpen) : "")
            if isOpen {
                DetailWell { summary }
            }
        }
    }

    private var rule: some View {
        Rectangle()
            .fill(theme.separator)
            .frame(height: Spacing.hairline)
            .frame(maxWidth: .infinity)
    }
}

private struct CompactionMarkerPreview: View {
    @State private var isOpen = true

    var body: some View {
        VStack(spacing: Spacing.l) {
            CompactionMarker("Conversation compacted", isOpen: isOpen) {
                isOpen.toggle()
            } summary: {
                Text(verbatim: "1. Move the auth to a middleware.\n2. The tests pass.").textStyle(.text)
            }
            CompactionMarker("Conversation compacted", isOpen: false, hasSummary: false) {
            } summary: {
                EmptyView()
            }
        }
    }
}

#Preview("Light") { CompactionMarkerPreview().previewSurface(.light, on: .surface, width: Size.readableChat) }

#Preview("Dark") { CompactionMarkerPreview().previewSurface(.dark, on: .surface, width: Size.readableChat) }
