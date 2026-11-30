import SwiftUI

extension View {
    /// Lays the segments on the grey track the view switcher and the profile bar share, so the top
    /// and the bottom of the sidebar read as one family.
    func segmentedTrack() -> some View {
        modifier(SegmentedTrackModifier())
    }

    /// The raised fill of a selected or hovered segment.
    func raisedSegment(_ isRaised: Bool) -> some View {
        modifier(RaisedSegmentModifier(isRaised: isRaised))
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

private struct RaisedSegmentModifier: ViewModifier {
    let isRaised: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background {
            if isRaised {
                RoundedRectangle(cornerRadius: Radius.small)
                    .fill(theme.segmentSelected)
                    .elevation(.raised)
            }
        }
    }
}
