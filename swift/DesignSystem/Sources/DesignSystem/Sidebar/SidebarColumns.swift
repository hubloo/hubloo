import SwiftUI

/// SidebarColumns lays out the two columns of a block of the sidebar, each a stack of lines of the
/// same height: the leading lines, which take the width left, and the trailing lines, at their own
/// width on the right. Both columns are centred on each other, or start at the top when told. A
/// leading line gives way only to the trailing lines beside it, so a long title is not cut for the
/// width of a count two lines below.
///
/// Its children are the leading lines then the trailing lines, the latter marked with
/// `.sidebarTrailing()`.
struct SidebarColumns: Layout {
    /// Whether the columns start at the top rather than being centred on each other.
    var alignsTop = false
    var spacing: CGFloat = Spacing.s
    var lineHeight: CGFloat = Size.sidebarLine

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (leading, trailing) = columns(subviews)
        return Self.size(
            proposedWidth: proposal.width, leadingWidths: leading.map { $0.sizeThatFits(.unspecified).width },
            trailingWidths: trailing.map { $0.sizeThatFits(.unspecified).width }, spacing: spacing,
            lineHeight: lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (leading, trailing) = columns(subviews)
        let trailingWidths = trailing.map { $0.sizeThatFits(.unspecified).width }
        let widths = Self.leadingWidths(
            blockWidth: bounds.width, leadingCount: leading.count, trailingWidths: trailingWidths,
            alignsTop: alignsTop, spacing: spacing)
        let offsets = Self.offsets(leadingCount: leading.count, trailingCount: trailing.count, alignsTop: alignsTop)
        for (index, line) in leading.enumerated() {
            let width = widths[index]
            line.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + (offsets.leading + CGFloat(index)) * lineHeight),
                anchor: .topLeading, proposal: ProposedViewSize(width: width, height: lineHeight))
        }
        for (index, line) in trailing.enumerated() {
            line.place(
                at: CGPoint(x: bounds.maxX, y: bounds.minY + (offsets.trailing + CGFloat(index)) * lineHeight),
                anchor: .topTrailing, proposal: ProposedViewSize(width: trailingWidths[index], height: lineHeight))
        }
    }

    private func columns(_ subviews: Subviews) -> (leading: [LayoutSubview], trailing: [LayoutSubview]) {
        (subviews.filter { !$0[TrailingLine.self] }, subviews.filter { $0[TrailingLine.self] })
    }

    /// size is the size of a block: the width offered, or its widest lines side by side when none is,
    /// and as many lines as its longer column holds.
    nonisolated static func size(
        proposedWidth: CGFloat?, leadingWidths: [CGFloat], trailingWidths: [CGFloat], spacing: CGFloat,
        lineHeight: CGFloat
    ) -> CGSize {
        let lines = CGFloat(max(leadingWidths.count, trailingWidths.count))
        let width = proposedWidth ?? (leadingWidths.max() ?? 0) + spacing + (trailingWidths.max() ?? 0)
        return CGSize(width: width, height: lines * lineHeight)
    }

    /// leadingWidths are the widths each leading line is offered in a block blockWidth wide: what the
    /// trailing lines beside it and the spacing leave, never below zero.
    nonisolated static func leadingWidths(
        blockWidth: CGFloat, leadingCount: Int, trailingWidths: [CGFloat], alignsTop: Bool, spacing: CGFloat
    ) -> [CGFloat] {
        reservedWidths(leadingCount: leadingCount, trailingWidths: trailingWidths, alignsTop: alignsTop).map {
            max(blockWidth - ($0 > 0 ? $0 + spacing : 0), 0)
        }
    }

    /// offsets are where the first line of each column stands, in lines from the top of the block.
    nonisolated static func offsets(leadingCount: Int, trailingCount: Int, alignsTop: Bool) -> (
        leading: CGFloat, trailing: CGFloat
    ) {
        guard !alignsTop else { return (0, 0) }
        let lines = max(leadingCount, trailingCount)
        return (CGFloat(lines - leadingCount) / 2, CGFloat(lines - trailingCount) / 2)
    }

    /// reservedWidths are, for each leading line, the width of the widest trailing line it shares
    /// some height with: what it leaves on its right.
    nonisolated static func reservedWidths(leadingCount: Int, trailingWidths: [CGFloat], alignsTop: Bool)
        -> [CGFloat]
    {
        let offsets = offsets(leadingCount: leadingCount, trailingCount: trailingWidths.count, alignsTop: alignsTop)
        return (0..<leadingCount).map { index in
            let top = offsets.leading + CGFloat(index)
            return trailingWidths.enumerated().reduce(0) { widest, trailing in
                let start = offsets.trailing + CGFloat(trailing.offset)
                let overlaps = start < top + 1 && top < start + 1
                return overlaps ? max(widest, trailing.element) : widest
            }
        }
    }
}

private struct TrailingLine: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// Places the line in the trailing column of a `SidebarColumns`.
    func sidebarTrailing() -> some View {
        layoutValue(key: TrailingLine.self, value: true)
    }
}
