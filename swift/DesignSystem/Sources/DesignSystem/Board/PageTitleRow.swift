import SwiftUI

/// PageTitleRow lays out the title of a page and what is done with the page: on one line, the actions
/// at its end, while the whole title fits before them, else the actions on a line under it, so a page
/// never cuts its title for its buttons. Its two children are the title, then the actions.
public struct PageTitleRow: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let (title, actions) = (subviews[0].dimensions(in: .unspecified), subviews[1].dimensions(in: .unspecified))
        let width = proposal.width ?? title.width + Spacing.s + actions.width
        guard Self.fits(title: title.width, actions: actions.width, in: width) else {
            let height = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            return CGSize(width: width, height: height + Spacing.s + actions.height)
        }
        let baseline = max(title[.firstTextBaseline], actions[.firstTextBaseline])
        let under = max(title.height - title[.firstTextBaseline], actions.height - actions[.firstTextBaseline])
        return CGSize(width: width, height: baseline + under)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (title, actions) = (subviews[0].dimensions(in: .unspecified), subviews[1].dimensions(in: .unspecified))
        guard Self.fits(title: title.width, actions: actions.width, in: bounds.width) else {
            let line = ProposedViewSize(width: bounds.width, height: nil)
            subviews[0].place(at: bounds.origin, proposal: line)
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + subviews[0].sizeThatFits(line).height + Spacing.s),
                proposal: .unspecified)
            return
        }
        let baseline = max(title[.firstTextBaseline], actions[.firstTextBaseline])
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + baseline - title[.firstTextBaseline]),
            proposal: ProposedViewSize(width: bounds.width - actions.width - Spacing.s, height: nil))
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - actions.width, y: bounds.minY + baseline - actions[.firstTextBaseline]),
            proposal: .unspecified)
    }

    /// Whether a title and actions of the given widths stand on one line of width.
    static func fits(title: CGFloat, actions: CGFloat, in width: CGFloat) -> Bool {
        title + Spacing.s + actions <= width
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
