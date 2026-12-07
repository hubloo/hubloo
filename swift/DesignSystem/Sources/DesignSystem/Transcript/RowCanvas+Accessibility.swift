#if os(macOS)
    import AppKit

    extension RowCanvas {
        public override func isAccessibilityElement() -> Bool { true }
        public override func accessibilityRole() -> NSAccessibility.Role? { .group }

        public override func accessibilityLabel() -> String? {
            rowLayout.spokenText
        }

        /// The text selected in the row. Its range is not given: the value VoiceOver reads of a row
        /// is its label, not the texts the selection counts in.
        public override func accessibilitySelectedText() -> String? {
            guard !selectedRanges.isEmpty else { return nil }
            return SelectionText.text(of: rowLayout, ranges: selectedRanges)
        }

        /// The actions of the row and the links of its texts, each an element of its own, then the
        /// views it holds in its slots, as the open detail of a tool or the hosted body of a card,
        /// which VoiceOver reaches as it would anywhere else. A button that cannot act is among the
        /// actions where it stands, dimmed, and a press on it does nothing.
        public override func accessibilityChildren() -> [Any]? {
            let origin = contentOrigin
            return buttons(from: origin) + links(from: origin) + NSAccessibility.unignoredChildren(from: hostedViews)
        }

        /// The actions of the row in their order, each button that cannot act put before the first
        /// action it reads before: above it, or on its line and further left.
        private func buttons(from origin: CGPoint) -> [Any] {
            let hits = rowLayout.hits
            var disabled = rowLayout.disabledButtons[...]
            var buttons: [Any] = []
            func dimmed(_ button: RowDisabledButton) -> RowAccessibilityButton {
                RowAccessibilityButton(
                    canvas: self, index: nil, label: button.label, isExpanded: nil,
                    frame: button.frame.offsetBy(dx: origin.x, dy: origin.y))
            }
            for index in hits.indices {
                while let next = disabled.first, Self.readsBefore(next.frame, hits[index].frame) {
                    buttons.append(dimmed(next))
                    disabled.removeFirst()
                }
                let hit = hits[index]
                buttons.append(
                    RowAccessibilityButton(
                        canvas: self, index: index, label: hit.label, isExpanded: hit.isExpanded,
                        frame: hit.frame.offsetBy(dx: origin.x, dy: origin.y)))
            }
            return buttons + disabled.map(dimmed)
        }

        /// Whether a reader reaches frame before other: above it, or beside it and further left.
        private static func readsBefore(_ frame: CGRect, _ other: CGRect) -> Bool {
            if frame.maxY <= other.minY { return true }
            if other.maxY <= frame.minY { return false }
            return frame.minX < other.minX
        }

        private func links(from origin: CGPoint) -> [Any] {
            var links: [Any] = []
            for (block, point) in rowLayout.texts {
                let text = block.text
                text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    // A link that opens nothing is not offered.
                    guard let url = TextBlock.safeLink(value) else { return }
                    let frame = block.rects(for: range).reduce(CGRect.null) { $0.union($1) }
                    links.append(
                        RowAccessibilityLink(
                            canvas: self, url: url, label: (text.string as NSString).substring(with: range),
                            frame: frame.offsetBy(dx: origin.x + point.x, dy: origin.y + point.y)))
                }
            }
            return links
        }
    }

    /// RowAccessibilityButton is an action of a row offered to VoiceOver: the hit at index of the
    /// row, or a button that cannot act, without an index, which VoiceOver reads dimmed.
    @MainActor
    final class RowAccessibilityButton: NSAccessibilityElement {
        private weak var canvas: RowCanvas?
        private let index: Int?

        init(canvas: RowCanvas, index: Int?, label: String, isExpanded: Bool?, frame: CGRect) {
            self.canvas = canvas
            self.index = index
            super.init()
            setAccessibilityRole(.button)
            setAccessibilityLabel(label)
            setAccessibilityEnabled(index != nil)
            if let isExpanded {
                setAccessibilityValue(AccessibilityText.expanded(isExpanded))
                setAccessibilityExpanded(isExpanded)
            }
            setAccessibilityParent(canvas)
            setAccessibilityFrameInParentSpace(frame)
        }

        // AppKit asks on the main thread: the element reads its row there.
        override nonisolated func accessibilityPerformPress() -> Bool {
            nonisolated(unsafe) let button = self
            return MainActor.assumeIsolated { button.press() }
        }

        private func press() -> Bool {
            guard let canvas, let index, canvas.rowLayout.hits.indices.contains(index) else { return false }
            canvas.perform(canvas.rowLayout.hits[index].action)
            return true
        }
    }

    /// RowAccessibilityLink is a link of the text of a row offered to VoiceOver, which opens it.
    @MainActor
    final class RowAccessibilityLink: NSAccessibilityElement {
        private weak var canvas: RowCanvas?
        let url: URL

        init(canvas: RowCanvas, url: URL, label: String, frame: CGRect) {
            self.canvas = canvas
            self.url = url
            super.init()
            setAccessibilityRole(.link)
            setAccessibilityLabel(label)
            setAccessibilityURL(url)
            setAccessibilityParent(canvas)
            setAccessibilityFrameInParentSpace(frame)
        }

        override nonisolated func accessibilityPerformPress() -> Bool {
            nonisolated(unsafe) let link = self
            return MainActor.assumeIsolated { link.open() }
        }

        private func open() -> Bool {
            guard let canvas else { return false }
            canvas.onLink?(url)
            return true
        }
    }
#endif
