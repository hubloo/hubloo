import SwiftUI

extension View {
    /// Lays the segments of a switcher on their grey track, the selected one named by selection.
    func segmentedTrack(selection: some Equatable) -> some View {
        modifier(SegmentedTrackModifier()).slidesSegments(to: selection)
    }

    /// Slides the fill of the selected segment to the option selection names, whatever changed it, a
    /// click, a shortcut or the app. Nothing else in the window moves with it: the selection is written
    /// without an animation, so what it shows animates on its own, or not at all.
    func slidesSegments(to selection: some Equatable) -> some View {
        animation(Motion.quick, value: selection)
    }
}

private struct SegmentedTrackModifier: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(Spacing.inset)
            .background(theme.fill, in: .rect(cornerRadius: Radius.well))
    }
}

/// SegmentLook is the fill of the selected segment, by the track it lies on.
enum SegmentLook {
    /// Raised on the grey track of a switcher.
    case raised
    /// Grey on the track of card color of a settings row or of a form.
    case flat
}

/// SwitcherSegment is one of the options of a switcher: its label, which takes the main color while it
/// is selected or under the pointer, over the fill of the selection while it is selected.
struct SwitcherSegment<Label: View>: View {
    var look = SegmentLook.raised
    let isSelected: Bool
    let namespace: Namespace.ID
    let select: () -> Void
    @ViewBuilder let label: (TextTone) -> Label
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: select) {
            label(isSelected || isHovered ? .primary : .secondary)
                .background {
                    if isSelected { selection.matchedGeometryEffect(id: "selection", in: namespace) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var selection: some View {
        switch look {
        case .raised:
            RoundedRectangle(cornerRadius: Radius.small).fill(theme.segmentSelected).elevation(.raised)
        case .flat:
            RoundedRectangle(cornerRadius: Radius.tight).fill(theme.surfaceSecondary)
        }
    }
}
