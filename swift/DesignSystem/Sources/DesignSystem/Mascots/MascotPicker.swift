import SwiftUI

/// MascotTile is a choice of mascot in the onboarding and the profile: the drawing on its
/// background, ringed with the accent when it is the one picked.
public struct MascotTile: View {
    let style: MascotStyle
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    /// MascotTile shows the mascot of style in its colors, and picks it with action.
    public init(_ style: MascotStyle, isSelected: Bool, action: @escaping () -> Void) {
        self.style = style
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            MascotView(style.mascot, color: style.color.color, faceColor: style.background.color)
                .frame(width: Size.mascotInTile, height: Size.mascotInTile)
                .frame(maxWidth: .infinity)
                .frame(height: Size.largeAvatar)
                .background(style.background.color, in: .rect(cornerRadius: Radius.card))
                .padding(Spacing.xxxs)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Radius.card)
                            .strokeBorder(theme.accent, lineWidth: Spacing.xxxs)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.mascot.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// ColorSwatch is a choice of color for the avatar: a round sample, ringed with the accent when it
/// is the one picked.
public struct ColorSwatch: View {
    let color: Color
    let label: String
    let isSelected: Bool
    let isEnabled: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    /// ColorSwatch shows color and picks it with action; label names it for accessibility. A swatch
    /// that is not enabled steps back and cannot be picked.
    public init(
        _ color: Color, label: String, isSelected: Bool, isEnabled: Bool = true, action: @escaping () -> Void
    ) {
        self.color = color
        self.label = label
        self.isSelected = isSelected
        self.isEnabled = isEnabled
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
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : Opacity.unavailable)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension MascotBackground {
    /// title names the color, for accessibility.
    public var title: String {
        switch self {
        case .orange: String(localized: "Orange", bundle: #bundle)
        case .blue: String(localized: "Blue", bundle: #bundle)
        case .teal: String(localized: "Teal", bundle: #bundle)
        case .green: String(localized: "Green", bundle: #bundle)
        case .purple: String(localized: "Purple", bundle: #bundle)
        case .pink: String(localized: "Pink", bundle: #bundle)
        case .ink: String(localized: "Ink", bundle: #bundle)
        case .cream: String(localized: "Cream", bundle: #bundle)
        }
    }
}

extension MascotColor {
    /// title names the color, for accessibility.
    public var title: String {
        switch self {
        case .white: String(localized: "White", bundle: #bundle)
        case .ink: String(localized: "Ink", bundle: #bundle)
        case .yellow: String(localized: "Yellow", bundle: #bundle)
        case .orange: String(localized: "Orange", bundle: #bundle)
        case .sky: String(localized: "Sky", bundle: #bundle)
        case .rose: String(localized: "Rose", bundle: #bundle)
        }
    }
}

private struct MascotPickerPreview: View {
    @State private var style = MascotStyle.standard

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(spacing: Spacing.sm) {
                ForEach(Mascot.allCases, id: \.self) { mascot in
                    MascotTile(
                        MascotStyle(mascot: mascot, background: style.background, color: style.color),
                        isSelected: mascot == style.mascot
                    ) { style.mascot = mascot }
                }
            }
            HStack(spacing: Spacing.s) {
                ForEach(MascotBackground.allCases, id: \.self) { background in
                    ColorSwatch(background.color, label: background.title, isSelected: background == style.background) {
                        style = style.on(background)
                    }
                }
            }
        }
    }
}

#Preview("Light") { MascotPickerPreview().previewSurface(.light, width: Size.onboarding) }

#Preview("Dark") { MascotPickerPreview().previewSurface(.dark, width: Size.onboarding) }
