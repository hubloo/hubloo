#if os(macOS)
    import SwiftUI

    /// GalleryCardApproval is the approval card of the gallery, which `request_approval` shows:
    /// waiting on the user, then one that cannot be undone, its button named after its action.
    struct GalleryCardApproval: View {
        var body: some View {
            GalleryCardEntry("ApprovalCard (request_approval)", layout: Self.layout)
            GalleryCardEntry("ApprovalCard (request_approval), destructive", layout: Self.destructive)
        }

        /// The facts and the command of a push.
        static let content = ApprovalCardContent(
            details: [
                .init(label: "Branch", value: "feat/idle-compaction", mono: true), .init(label: "Commits", value: "4"),
                .init(label: "Into", value: "main", mono: true),
            ],
            command: "git push -u origin feat/idle-compaction")

        /// The card as the conversation draws it, waiting on the user.
        static func layout(width: CGFloat) -> RowLayout {
            card(
                CardHeader(symbol: .shield, title: "Push the branch and open the pull request?"), content: content,
                width: width)
        }

        /// A card whose action cannot be undone.
        static func destructive(width: CGFloat) -> RowLayout {
            let content = ApprovalCardContent(
                details: [
                    .init(label: "Database", value: "staging", mono: true), .init(label: "Size", value: "4.2 GB"),
                ],
                command: "dropdb --if-exists staging", destructive: true, verb: .delete)
            return card(
                CardHeader(symbol: .warning, title: "Delete the staging database?"), content: content, width: width)
        }

        private static func card(_ header: CardHeader, content: ApprovalCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: .waiting(decline: .refuse(locale: .current)), isOpen: false, isSending: false,
                buttons: ConversationLayouts.approvalButtons(content, locale: .current), actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.approvalBody(content, width: $0, locale: .current) }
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
