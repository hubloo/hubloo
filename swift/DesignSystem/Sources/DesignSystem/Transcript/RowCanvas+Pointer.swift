#if os(macOS)
    import AppKit

    extension RowCanvas {
        /// The pointer moved over the row, to a point of the row: the conversation follows it once
        /// for all its rows, rather than each row with an area of its own that moves as it scrolls.
        public func pointerMoved(to point: CGPoint) {
            isHovered = true
            let origin = contentOrigin
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            hovered = hit(at: local)
            if hovered != nil || link(at: local) != nil {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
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
            if pressed == nil, event.clickCount == 1, let url = link(at: point) {
                onLink?(url)
                return
            }
            super.mouseUp(with: event)
        }
    }
#endif
