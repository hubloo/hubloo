import SwiftUI

/// ComposerBar lays out the line of controls under the text of a composer: the paperclip and the chips
/// from its start, the button that sends at its end. Where they do not fit on one line, as in the small
/// chat of a task, the chips take a line of their own above the paperclip and the button, rather than
/// lose their names. Its first child is the paperclip; those that stand at its end are marked with
/// `.composerBarEnd()`.
public struct ComposerBar: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        let width = proposal.width ?? Self.length(ideal)
        let heights = lines(of: subviews, width: width).map { height(of: $0.leading + $0.trailing, in: subviews) }
        return CGSize(width: width, height: heights.reduce(0, +) + Spacing.xs * CGFloat(max(heights.count - 1, 0)))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var top = bounds.minY
        for line in lines(of: subviews, width: bounds.width) {
            let height = height(of: line.leading + line.trailing, in: subviews)
            let trailing = line.trailing.map { subviews[$0].sizeThatFits(.unspecified).width }
            let taken = trailing.isEmpty ? 0 : Self.length(trailing) + Spacing.xs
            let leading = Self.widths(
                line.leading.map { subviews[$0].sizeThatFits(.unspecified).width }, in: bounds.width - taken)
            place(line.leading, widths: leading, from: bounds.minX, middle: top + height / 2, subviews: subviews)
            place(
                line.trailing, widths: trailing, from: bounds.maxX - Self.length(trailing), middle: top + height / 2,
                subviews: subviews)
            top += height + Spacing.xs
        }
    }

    /// Line is a line of the bar: the children at its start, and those at its end.
    private struct Line {
        let leading: [Int]
        let trailing: [Int]
    }

    private func lines(of subviews: Subviews, width: CGFloat) -> [Line] {
        let trailing = subviews.indices.filter { subviews[$0][ComposerBarEnd.self] }
        let leading = subviews.indices.filter { !subviews[$0][ComposerBarEnd.self] }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard Self.length(ideal) > width, leading.count > 1 else {
            return [Line(leading: leading, trailing: trailing)]
        }
        return [
            Line(leading: Array(leading.dropFirst()), trailing: []),
            Line(leading: Array(leading.prefix(1)), trailing: trailing),
        ]
    }

    private func height(of children: [Int], in subviews: Subviews) -> CGFloat {
        children.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0
    }

    private func place(
        _ children: [Int], widths: [CGFloat], from start: CGFloat, middle: CGFloat, subviews: Subviews
    ) {
        var start = start
        for (child, width) in zip(children, widths) {
            subviews[child].place(
                at: CGPoint(x: start, y: middle), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: nil))
            start += width + Spacing.xs
        }
    }

    /// The length of a line of children of the given widths, with the gaps between them.
    static func length(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + Spacing.xs * CGFloat(max(widths.count - 1, 0))
    }

    /// The widths children take of a line of the given length: their own while they fit, else the
    /// widest give way first, down to an equal share.
    static func widths(_ ideal: [CGFloat], in length: CGFloat) -> [CGFloat] {
        var left = length - Spacing.xs * CGFloat(max(ideal.count - 1, 0))
        var widths = ideal
        for (rank, index) in ideal.indices.sorted(by: { ideal[$0] < ideal[$1] }).enumerated() {
            widths[index] = min(ideal[index], max(left / CGFloat(ideal.count - rank), 0))
            left -= widths[index]
        }
        return widths
    }
}

private struct ComposerBarEnd: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// Puts the view at the end of a ComposerBar.
    public func composerBarEnd() -> some View {
        layoutValue(key: ComposerBarEnd.self, value: true)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct ComposerBarPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            bar.frame(width: Size.chatMinimum)
            bar.frame(width: Size.menu)
        }
    }

    private var bar: some View {
        ComposerBar {
            PlainIconButton(.paperclip, help: "Attach") {}
            ActionButton("Opus 5.5 High") {}
            ActionButton("Accept Edits") {}
            SendButton(isRunning: false, isEnabled: true) {}.composerBarEnd()
        }
    }
}

#Preview("Light") { ComposerBarPreview().previewSurface(.light) }

#Preview("Dark") { ComposerBarPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
