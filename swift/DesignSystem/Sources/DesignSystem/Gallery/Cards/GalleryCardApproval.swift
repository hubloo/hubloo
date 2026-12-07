#if os(macOS)
    import SwiftUI

    /// GalleryCardApproval is the approval card of the gallery, which `request_approval` shows: its
    /// fallback until the element draws its body.
    struct GalleryCardApproval: View {
        var body: some View {
            GalleryCardEntry("ApprovalCard (request_approval)", layout: Self.layout)
        }

        /// The card as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.fallbackCard(
                header: CardHeader(symbol: .shield, title: "Push the branch and open the pull request?"),
                text: "Branch feat/idle-compaction, 4 commits, into main: git push -u origin feat/idle-compaction",
                width: width)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardApproval.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardApproval.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
