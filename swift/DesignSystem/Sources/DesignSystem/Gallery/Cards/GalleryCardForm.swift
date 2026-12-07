#if os(macOS)
    import SwiftUI

    /// GalleryCardForm is the form card of the gallery, which `ask_form` shows: waiting on the user,
    /// then with a value it keeps from being sent, then sent and opened.
    struct GalleryCardForm: View {
        var body: some View {
            GalleryCardEntry("FormCard (ask_form)", layout: Self.layout)
            GalleryCardEntry("FormCard (ask_form), a value out of bounds", layout: Self.problem)
            GalleryCardEntry("FormCard (ask_form), sent", layout: Self.sent)
        }

        static let header = CardHeader(symbol: .form, title: "Settings of the release")

        /// The fields of a release, each holding the value the form proposes.
        static let content = FormCardContent(fields: [
            .init(id: "bump", label: "Version", kind: .choice("minor", options: ["patch", "minor", "major"])),
            .init(
                id: "branch", label: "Branch", hint: "The branch the release is cut from.", isRequired: true,
                kind: .text("main", placeholder: "main")),
            .init(id: "draft", label: "Publish as a draft", kind: .toggle(true)),
            .init(id: "reviewers", label: "Reviewers", kind: .number("2", min: 1, max: 5, isWhole: true)),
            .init(id: "notes", label: "Notes", kind: .text("", placeholder: "What changed", multiline: true)),
        ])

        /// The card as the conversation draws it, waiting on the user.
        static func layout(width: CGFloat) -> RowLayout {
            waiting(content, width: width)
        }

        /// A card whose number is above the most it takes, its Send disabled.
        static func problem(width: CGFloat) -> RowLayout {
            var content = Self.content
            content.fields[3].kind = .number("9", min: 1, max: 5, isWhole: true)
            content.fields[3].problem = .above(5)
            content.canSend = false
            return waiting(content, width: width)
        }

        /// The card once sent, opened on the values the user sent.
        static func sent(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: header,
                state: .answered(summary: ConversationLayouts.formSummary(locale: .current), time: "14:32"),
                isOpen: true, isSending: false, buttons: [], actions: [], width: width, locale: .current
            ) { ConversationLayouts.formValues(content, width: $0, locale: .current) }
        }

        private static func waiting(_ content: FormCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: .waiting(decline: .cancel(locale: .current)), isOpen: false, isSending: false,
                buttons: ConversationLayouts.formButtons(canSend: content.canSend, locale: .current), actions: [],
                width: width, locale: .current
            ) { inner in
                let poster = ConversationLayouts.formBody(content, width: inner, readingSize: .medium, locale: .current)
                return CardBody.slot(
                    entryID: "gallery-form", height: poster.height, poster: poster, isActive: false,
                    activateLabel: ConversationLayouts.formActivateLabel(locale: .current), width: inner)
            }
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardForm.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardForm.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
