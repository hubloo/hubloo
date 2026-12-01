import SwiftUI

/// DropZone is what a place a drag may land on shows while the drag hovers it: a tint over the
/// place and, in its middle, what the drop does, written in a pill. A drop refused takes the tint of
/// danger and says why. It takes no click and says nothing to VoiceOver, which never drags.
public struct DropZone: View {
    let label: String
    let isRefused: Bool
    @Environment(\.theme) private var theme

    /// The zone of a drop that does label, refused when isRefused.
    public init(_ label: String, isRefused: Bool = false) {
        self.label = label
        self.isRefused = isRefused
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: Radius.card)
            .fill(isRefused ? theme.dropRefusedFill : theme.dropFill)
            .overlay {
                Text(label)
                    .textStyle(.subtitle, tone: .onAccent, weight: .semibold)
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.sm)
                    .padding(.vertical, Spacing.xxs)
                    .background(isRefused ? theme.dangerFill : theme.accentFill, in: .capsule)
                    .padding(Spacing.s)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct DropZonePreview: View {
    var body: some View {
        HStack(spacing: Spacing.s) {
            DropZone("Add to group")
            DropZone("No room", isRefused: true)
        }
        .frame(height: Size.largeAvatar * 3)
        .padding(Spacing.s)
    }
}

#Preview("Light") { DropZonePreview().previewSurface(.light, on: .surface, width: Size.gallery) }

#Preview("Dark") { DropZonePreview().previewSurface(.dark, on: .surface, width: Size.gallery) }
