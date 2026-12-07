#if os(macOS)
    import SwiftUI

    /// GalleryCardChoice is the choice card of the gallery, which `ask_choice` shows: a question of
    /// one option waiting on the user, which takes an answer in their own words too, then a question
    /// of several options, two of them checked.
    struct GalleryCardChoice: View {
        var body: some View {
            GalleryCardEntry("ChoiceCard (ask_choice)", layout: Self.layout)
            GalleryCardEntry("ChoiceCard (ask_choice), several", layout: Self.several)
        }

        /// Where to keep the views the agent shows, one option to pick.
        static let content = ChoiceCardContent(
            options: [
                .init(
                    label: "In the events of the session",
                    detail: "They live with the thread, replay and sync like the rest, with no migration.",
                    recommended: true),
                .init(
                    label: "In a table of their own",
                    detail: "Simpler to update in place, but a second path to sync to the app."),
            ],
            other: .field(entryID: "gallery", isActive: false))

        /// The card as the conversation draws it, waiting on the user.
        static func layout(width: CGFloat) -> RowLayout {
            card(CardHeader(symbol: .choice, title: "Where should the views the agent shows live?"), content, width)
        }

        /// A card of several options, two checked.
        static func several(width: CGFloat) -> RowLayout {
            let content = ChoiceCardContent(
                options: [
                    .init(label: "Lint", recommended: true), .init(label: "Unit tests", recommended: true),
                    .init(label: "Screenshots of the cards"), .init(label: "Drift of the generated code"),
                ],
                multiple: true, picked: [0, 1])
            return card(CardHeader(symbol: .choice, title: "Which checks should run before the push?"), content, width)
        }

        private static func card(_ header: CardHeader, _ content: ChoiceCardContent, _ width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: .waiting(decline: .dismiss(locale: .current)), isOpen: false,
                isSending: false,
                buttons: ConversationLayouts.choiceButtons(content, canSend: !content.picked.isEmpty, locale: .current),
                actions: [], width: width, locale: .current
            ) { ConversationLayouts.choiceBody(content, width: $0, locale: .current) }
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardChoice.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardChoice.several)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
