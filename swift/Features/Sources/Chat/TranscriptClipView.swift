import AppKit

/// TranscriptClipView is the clip view of the conversation. A clip view constrains its bounds to
/// its document again whenever the document's frame changes: a conversation that shrinks at the
/// bottom under a gesture of the reader, a spinner giving way to the text being written, would pull
/// the view up by the height that went, under the reader's fingers. While a gesture of the reader
/// moves the view, the view stays where the gesture took it, past the edge if need be, and comes
/// back to the edge once the gesture ends.
final class TranscriptClipView: NSClipView {
    /// Whether a gesture of the reader moves the view.
    var isReaderScrolling: () -> Bool = { false }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        let constrained = super.constrainBoundsRect(proposedBounds)
        // Only the view held where it stands is kept: a scroll to another offset is constrained as
        // AppKit constrains it.
        guard isReaderScrolling(), abs(proposedBounds.minY - bounds.minY) < 0.25,
            abs(constrained.minY - proposedBounds.minY) > 0.25
        else { return constrained }
        var held = constrained
        held.origin.y = proposedBounds.minY
        return held
    }

}
