import SwiftUI

/// The bar at the bottom of the sidebar, styled like the view switcher: the avatar and the first
/// name of the user, then a gear segment that opens the settings.
public struct ProfileBar: View {
    let name: String
    let avatar: MascotStyle
    let onProfile: () -> Void
    let onSettings: () -> Void
    @State private var hovered: Segment?
    @Environment(\.theme) private var theme

    private enum Segment {
        case profile
        case settings
    }

    /// The bar of the given user, with the actions of its two segments.
    public init(
        name: String, avatar: MascotStyle, onProfile: @escaping () -> Void = {}, onSettings: @escaping () -> Void
    ) {
        self.name = name
        self.avatar = avatar
        self.onProfile = onProfile
        self.onSettings = onSettings
    }

    public var body: some View {
        HStack(spacing: Spacing.inset) {
            Button(action: onProfile) {
                HStack(spacing: Spacing.s) {
                    MascotAvatar(avatar)
                    Text(name)
                        .textStyle(.heading, tone: .primary, weight: .medium)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Spacing.xxs)
                .padding(.leading, Spacing.xxs)
                .padding(.trailing, Spacing.s)
                .raisedSegment(hovered == .profile)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 ? .profile : nil }
            Button(action: onSettings) {
                Image(.settings)
                    .iconSize(.large)
                    .foregroundStyle(hovered == .settings ? theme.textPrimary : theme.textSecondary)
                    .frame(width: Size.segment)
                    .frame(maxHeight: .infinity)
                    .raisedSegment(hovered == .settings)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 ? .settings : nil }
            .help("Réglages")
            .accessibilityLabel("Réglages")
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(Motion.quick, value: hovered)
        .segmentedTrack()
    }
}

#Preview("Light") {
    ProfileBar(name: "Maxime", avatar: .standard) {}
        .previewSurface(.light, on: .background, width: Size.sidebar)
}

#Preview("Dark") {
    ProfileBar(name: "Maxime", avatar: MascotStyle(mascot: .robot, background: .blue, color: .yellow)) {}
        .previewSurface(.dark, on: .background, width: Size.sidebar)
}
