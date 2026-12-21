import SwiftUI

/// The avatar of a user: a rounded square of their color with the first letter of their name, in
/// white or ink, whichever stands out more. A blank name shows a person instead.
public struct Avatar: View {
    let name: String
    let color: AvatarColor
    let size: CGFloat

    /// The avatar of name in color; its letter and its corners grow with its size.
    public init(name: String, color: AvatarColor, size: CGFloat = Size.avatar) {
        self.name = name
        self.color = color
        self.size = size
    }

    // The letter and the corners scale with the avatar, so it reads the same at every size: the
    // letter is a part of the drawing, not a text style.
    private static let letterRatio: CGFloat = 0.5
    private static let cornerRatio: CGFloat = 0.29

    public var body: some View {
        mark
            .font(.system(size: (size * Self.letterRatio).rounded(), weight: .semibold))
            .foregroundStyle(color.letterColor)
            .frame(width: size, height: size)
            .background(color.color, in: .rect(cornerRadius: size * Self.cornerRatio))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var mark: some View {
        if let initial = Self.initial(of: name) {
            Text(verbatim: initial)
        } else {
            Image(Symbol.person)
        }
    }

    /// initial is the first letter of name in upper case, nil when name is blank.
    nonisolated static func initial(of name: String) -> String? {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).localizedUppercase }
    }
}

private struct AvatarPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                Avatar(name: "Maxime", color: .standard, size: Size.welcomeAvatar)
                Avatar(name: "Maxime", color: .standard, size: Size.largeAvatar)
                Avatar(name: "", color: .standard, size: Size.largeAvatar)
            }
            HStack(spacing: Spacing.s) {
                ForEach(AvatarColor.allCases, id: \.self) { color in
                    Avatar(name: "Maxime", color: color)
                }
            }
        }
    }
}

#Preview("Light") { AvatarPreview().previewSurface(.light) }

#Preview("Dark") { AvatarPreview().previewSurface(.dark) }
