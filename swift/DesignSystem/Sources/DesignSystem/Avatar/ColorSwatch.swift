import SwiftUI

/// ColorSwatch is a choice of color for the avatar: a round sample, ringed with the accent when it
/// is the one picked.
public struct ColorSwatch: View {
    let color: Color
    let label: String
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    /// ColorSwatch shows color and picks it with action; label names it for accessibility.
    public init(_ color: Color, label: String, isSelected: Bool, action: @escaping () -> Void) {
        self.color = color
        self.label = label
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: Size.pickerSwatch, height: Size.pickerSwatch)
                .elevation(.raised)
                .padding(Spacing.inset)
                .overlay {
                    if isSelected {
                        Circle().strokeBorder(theme.accent, lineWidth: Spacing.xxxs)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ColorSwatchPreview: View {
    @State private var picked = AvatarColor.standard

    var body: some View {
        HStack(spacing: Spacing.s) {
            ForEach(AvatarColor.allCases, id: \.self) { color in
                ColorSwatch(color.color, label: color.title, isSelected: color == picked) { picked = color }
            }
        }
    }
}

#Preview("Light") { ColorSwatchPreview().previewSurface(.light, width: Size.onboarding) }

#Preview("Dark") { ColorSwatchPreview().previewSurface(.dark, width: Size.onboarding) }
