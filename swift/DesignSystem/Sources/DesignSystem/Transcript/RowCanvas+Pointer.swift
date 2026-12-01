#if os(macOS)
    import AppKit

    /// RowCursor is the pointer over a point of a row: a hand over what a click runs or opens, an
    /// I-beam over the text a reader selects, the arrow elsewhere.
    public enum RowCursor: Equatable, Sendable {
        case arrow
        case text
        case link

        /// The cursor of AppKit it stands for.
        @MainActor public var nsCursor: NSCursor {
            switch self {
            case .arrow: .arrow
            case .text: .iBeam
            case .link: .pointingHand
            }
        }
    }

    extension RowCanvas {
        /// The pointer moved over the row, to a point of the row: the conversation follows it once
        /// for all its rows, rather than each row with an area of its own that moves as it scrolls.
        public func pointerMoved(to point: CGPoint) {
            isHovered = true
            let origin = contentOrigin
            hovered = hit(at: CGPoint(x: point.x - origin.x, y: point.y - origin.y))
            cursor(at: point)?.nsCursor.set()
        }

        /// The pointer over a point of the row: a hand over an action or a link, an I-beam over a
        /// text the reader selects, as far as it shows, a folded one down to its fold, the arrow over
        /// a label of the row or nothing; nil over a view of its own in a slot of the row, which sets
        /// its own.
        public func cursor(at point: CGPoint) -> RowCursor? {
            let origin = contentOrigin
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            if rowLayout.slots.contains(where: { $0.frame.contains(local) }) { return nil }
            if hit(at: local) != nil || link(at: local) != nil { return .link }
            let overText = rowLayout.items.contains { item in
                guard case .text(let block, _, _) = item, block.isSelectable else { return false }
                return item.frame.contains(local)
            }
            return overText ? .text : .arrow
        }

        /// The pointer left the row.
        public func pointerLeft() {
            isHovered = false
            hovered = nil
        }

        public override func mouseDown(with event: NSEvent) {
            pressed = hit(at: point(of: event))
            if pressed == nil { super.mouseDown(with: event) }
        }

        public override func mouseUp(with event: NSEvent) {
            let point = point(of: event)
            defer { pressed = nil }
            if let pressed, pressed == hit(at: point) {
                perform(rowLayout.hits[pressed].action)
                return
            }
            super.mouseUp(with: event)
        }
    }
#endif
