import SwiftUI

/// The bar at the bottom of the sidebar, in two separate blocks: on the leading edge the avatar and
/// the first name of the user, as wide as the name and cut past a maximum; on the trailing edge the
/// square gear button that opens the settings.
public struct ProfileBar: View {
    let name: String
    let avatar: MascotStyle
    let onProfile: () -> Void
    let onSettings: () -> Void
    @State private var isProfileHovered = false
    @Environment(\.theme) private var theme

    /// The bar of the given user, with the actions of its two blocks.
    public init(
        name: String, avatar: MascotStyle, onProfile: @escaping () -> Void = {}, onSettings: @escaping () -> Void
    ) {
        self.name = name
        self.avatar = avatar
        self.onProfile = onProfile
        self.onSettings = onSettings
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Button(action: onProfile) {
                CappedWidth(maxWidth: Size.profileName) {
                    HStack(spacing: Spacing.s) {
                        MascotAvatar(avatar)
                        Text(name)
                            .textStyle(.heading, tone: .primary, weight: .medium)
                            .lineLimit(1)
                    }
                    .padding(.leading, Spacing.xxs)
                    .padding(.trailing, Spacing.sm)
                    .frame(height: Size.profileBlock)
                }
                .background(
                    isProfileHovered ? theme.segmentSelected : theme.fill, in: .rect(cornerRadius: Radius.small)
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(Motion.quick) { isProfileHovered = hovering }
            }
            .help(name)
            Spacer(minLength: 0)
            SquareIconButton(.settings, help: String(localized: "Settings", bundle: #bundle), action: onSettings)
        }
    }
}

/// CappedWidth lays its content at the width it needs, never wider than maxWidth, where a text
/// below is cut: a frame with a maximum width would stretch to it instead.
private struct CappedWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? maxWidth, maxWidth)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

#Preview("Light") {
    VStack(alignment: .leading, spacing: Spacing.l) {
        ProfileBar(name: "Maxime", avatar: .standard) {}
        ProfileBar(name: "Marie-Charlotte-Alexandrine", avatar: .standard) {}
    }
    .previewSurface(.light, on: .background, width: Size.sidebar)
}

#Preview("Dark") {
    ProfileBar(name: "Maxime", avatar: MascotStyle(mascot: .robot, background: .blue, color: .yellow)) {}
        .previewSurface(.dark, on: .background, width: Size.sidebar)
}
