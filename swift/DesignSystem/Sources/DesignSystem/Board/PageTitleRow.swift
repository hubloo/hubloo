import SwiftUI

/// PageTitleRow lays out the title of a page and what is done with the page: the actions at the end of
/// its first line, a title too long for the room before them going on under it. Where they would leave
/// a long title less than half the row, the actions stand on a line under it instead. Its two children
/// are the title, then the actions.
public struct PageTitleRow: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let (line, actions) = (subviews[0].sizeThatFits(.unspecified), subviews[1].sizeThatFits(.unspecified))
        let width = proposal.width ?? line.width + Spacing.s + actions.width
        guard let room = Self.room(title: line.width, actions: actions.width, in: width) else {
            return CGSize(width: width, height: height(of: subviews[0], in: width) + Spacing.s + actions.height)
        }
        let drops = Self.drops(line: line.height, actions: actions.height)
        return CGSize(
            width: width,
            height: max(drops.title + height(of: subviews[0], in: room), drops.actions + actions.height))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (line, actions) = (subviews[0].sizeThatFits(.unspecified), subviews[1].sizeThatFits(.unspecified))
        guard let room = Self.room(title: line.width, actions: actions.width, in: bounds.width) else {
            let title = height(of: subviews[0], in: bounds.width)
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: title))
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: .unspecified)
            return
        }
        let drops = Self.drops(line: line.height, actions: actions.height)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + drops.title),
            proposal: ProposedViewSize(width: room, height: height(of: subviews[0], in: room)))
        subviews[1].place(
            at: CGPoint(x: bounds.maxX, y: bounds.minY + drops.actions), anchor: .topTrailing, proposal: .unspecified)
    }

    private func height(of title: LayoutSubview, in width: CGFloat) -> CGFloat {
        title.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }

    /// The width a title gets before actions of the given width in a row of width, all of it on one
    /// line or not; nil when the actions stand under it.
    static func room(title: CGFloat, actions: CGFloat, in width: CGFloat) -> CGFloat? {
        let room = width - Spacing.s - actions
        return title <= room || room >= width / 2 ? room : nil
    }

    /// How far under the top of the row a title and its actions start, for its first line, of the
    /// height line, to be centred on them.
    static func drops(line: CGFloat, actions: CGFloat) -> (title: CGFloat, actions: CGFloat) {
        (max((actions - line) / 2, 0), max((line - actions) / 2, 0))
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct PageTitleRowPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            row("Share a ride")
            row("Share a ride with a friend, live, on the web and in the app")
        }
    }

    private func row(_ title: String) -> some View {
        PageTitleRow {
            EditableText(title, placeholder: title, role: .title) { _ in }
            HStack(spacing: Spacing.s) {
                ActionButton("New chat") {}
                ActionMenu("Start the execution") { _ in MenuItem("In a chat") {} }
            }
            .fixedSize()
        }
    }
}

#Preview("Light") { PageTitleRowPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { PageTitleRowPreview().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
