import SwiftUI

/// A mascot drawn in its color, its face in the color of what lies behind it.
public struct MascotView: View {
    let mascot: Mascot
    let color: Color
    let faceColor: Color

    /// The given mascot in the given color, its eyes and mouth in the face color.
    public init(_ mascot: Mascot, color: Color, faceColor: Color) {
        self.mascot = mascot
        self.color = color
        self.faceColor = faceColor
    }

    public var body: some View {
        ZStack {
            MascotShape(mascot, part: .body).fill(color)
            MascotShape(mascot, part: .face).fill(faceColor)
            MascotShape(mascot, part: .details).fill(color)
            MascotShape(mascot, part: .blush).fill(faceColor.opacity(Opacity.blush))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel(mascot.title)
    }
}

/// The avatar of a user: a rounded square of the background color with the mascot on it.
public struct MascotAvatar: View {
    let style: MascotStyle
    let size: CGFloat

    /// The avatar of the given style; its corners grow with its size.
    public init(_ style: MascotStyle, size: CGFloat = Size.avatar) {
        self.style = style
        self.size = size
    }

    // The drawing and the corners scale with the avatar, so it reads the same at every size.
    private static let drawingRatio: CGFloat = 0.75
    private static let cornerRatio: CGFloat = 0.29

    public var body: some View {
        MascotView(style.mascot, color: style.color.color, faceColor: style.background.color)
            .frame(width: size * Self.drawingRatio, height: size * Self.drawingRatio)
            .frame(width: size, height: size)
            .background(style.background.color, in: .rect(cornerRadius: size * Self.cornerRatio))
    }
}

private struct MascotAvatarPreview: View {
    var body: some View {
        VStack(spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                ForEach(Mascot.allCases, id: \.self) { mascot in
                    MascotAvatar(MascotStyle(mascot: mascot, background: .orange, color: .ink), size: Size.largeAvatar)
                }
            }
            HStack(spacing: Spacing.s) {
                ForEach(MascotBackground.allCases, id: \.self) { background in
                    MascotAvatar(
                        MascotStyle(
                            mascot: .ghost, background: background, color: MascotStyle.suggestedColor(on: background)))
                }
            }
        }
    }
}

#Preview("Light") { MascotAvatarPreview().previewSurface(.light) }

#Preview("Dark") { MascotAvatarPreview().previewSurface(.dark) }
