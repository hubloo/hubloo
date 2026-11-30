import SwiftUI

/// WindowFrame lays the content of a window out at the size of the window, never smaller than a
/// fixed minimum, without asking the content for its own sizes. The window tracks the smallest and
/// largest sizes of its content each time the content changes: with a frame, that walks every view
/// of the window for each streamed word or typed key. The minimum of the window is a constant, so
/// the walk tells it nothing.
public struct WindowFrame: Layout {
    let minimum: CGSize

    /// A frame of the given minimum size.
    public init(minWidth: CGFloat, minHeight: CGFloat) {
        minimum = CGSize(width: minWidth, height: minHeight)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(
            width: max(proposal.width ?? minimum.width, minimum.width),
            height: max(proposal.height ?? minimum.height, minimum.height))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}
