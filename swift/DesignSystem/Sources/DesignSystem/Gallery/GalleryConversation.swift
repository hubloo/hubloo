import SwiftUI

/// A tool call of the gallery.
struct GalleryCall: Identifiable {
    let id: Int
    let content: ToolRowContent
}

/// The contents of the chat of the gallery, parsed once like the app parses them, off the views.
enum GallerySample {
    static let calls = [
        GalleryCall(id: 1, content: ToolRowContent(kind: .read, subject: "4 files read")),
        GalleryCall(id: 2, content: ToolRowContent(kind: .search, subject: "authenticate", count: "14", mono: true)),
        GalleryCall(id: 3, content: ToolRowContent(kind: .command, subject: "npm test", mono: true, result: .failed)),
        GalleryCall(id: 4, content: ToolRowContent(kind: .command, subject: "npm run build", mono: true)),
    ]

    static let text = InlineMarkdown.parse(
        "First I look at how the auth is done **today** in `users.ts`.")

    static let file = FileDiff(
        path: "src/middleware/auth.ts",
        unified: """
            @@ -10,4 +10,5 @@
             import { verify } from "../lib/jwt"
            -const token = req.headers.auth
            +export function requireAuth(req, res, next) {
            +  const token = bearer(req)
             next()
            """)

    static let plan = RenderedMarkdown.render(
        "1. Add `express-rate-limit`\n2. Limit /login to 5 attempts\n3. Test the edge case")

    static let markdown = RenderedMarkdown.render(
        """
        ## Ce qui change
        Le middleware `requireAuth` protège **toutes** les routes, *sauf* ~~aucune~~ `/health`. Détails sur \
        https://github.com/hubloo/hubloo.

        | Fichier | Rôle | Lignes |
        |:--------|:----:|-------:|
        | `src/middleware/auth.ts` | **middleware** | 42 |
        | `src/routes/users.ts` | routes *protégées* | 128 |

        1. Extraire la vérification du token
           - lire l'en-tête `Authorization`
           - refuser un token expiré
        2. Brancher le middleware

        - [x] Tests unitaires
        - [ ] Tests e2e

        > Les routes publiques restent listées dans `public.ts`.

        ---

        ```swift
        // Five tries a minute.
        func limiter(window: Duration = .seconds(60)) -> RateLimit {
            RateLimit(max: 5, window: window)
        }
        ```
        """)

    static let code = CodeSnippet(
        "export const limiter = rateLimit({\n  windowMs: 60_000,\n  max: 5,\n})\n\nrouter.post(\"/login\", limiter, login)",
        language: "ts")

    static let suggestions = [
        Suggestion(id: "review", symbol: .terminal, name: "/review", detail: "Review the branch"),
        Suggestion(id: "file", symbol: .document, name: "users.ts", detail: "src/routes"),
    ]
}

/// The chat.
struct GalleryChat: View {
    var body: some View {
        GalleryItem("UserBubble, AgentText, ToolRow, ChipDetail, LongOutput, FileCard, AgentGroupBlock") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                UserBubble("Move the auth of the routes to a middleware and add tests") { _ in }
                AgentText(GallerySample.text)
                VStack(alignment: .leading, spacing: Spacing.xxxs) {
                    ForEach(GallerySample.calls) { call in
                        ToolRow(call.content, isOpen: call.id == 1) {
                        } detail: {
                            ChipDetail {
                                DetailLine("src/routes/users.ts", symbol: .document, value: "88 lines")
                            }
                        }
                    }
                }
                ChipDetail {
                    LongOutput(
                        command: "npm run test:integration", lines: (1...12).map { " PASS  test/case\($0).test.ts" },
                        totalCount: 1240, onShowAll: {})
                }
                FileCard(GallerySample.file, isExpanded: true)
                AgentGroupBlock(
                    "3 sub-agents in parallel",
                    agents: [
                        SubagentSummary(id: "1", name: "Security", task: "audits the routes", status: .working),
                        SubagentSummary(id: "2", name: "Doc", task: "README updated", status: .done),
                    ]
                ) { _ in }
            }
        }
        GalleryItem("PlanCard, PastedTextPill, CodeBlock") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                PlanCard(GallerySample.plan)
                HStack {
                    Spacer()
                    PastedTextPill(lineCount: 240)
                }
                CodeBlock(GallerySample.code)
            }
        }
        GalleryItem("AgentMessage, Breadcrumb, EditableTitle") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                EditableTitle("Auth in a middleware") { _ in }
                Breadcrumb(parent: "Auth in a middleware", current: "Explore") {}
                AgentMessage(GallerySample.markdown)
            }
        }
        GalleryItem("CompactionMarker") {
            CompactionMarker("Conversation compacted", isOpen: true) {
            } summary: {
                Text(verbatim: "1. Move the auth to a middleware.\n2. The tests pass.").textStyle(.text)
            }
        }
        #if os(macOS)
            GalleryItem("DrawnPreview: a drawn row, its strokes and the fill of a card waiting") {
                DrawnPreview(width: Size.inspector) { GallerySample.drawing(width: $0) }
            }
        #endif
    }
}

/// The composer.
struct GalleryComposer: View {
    @State private var selectedSuggestion: Suggestion.ID? = "file"

    var body: some View {
        GalleryItem(
            "QueuedMessageBubble, QueuedActionLine, SuggestionList, ActivityLine, FailureLine, GlassPill, GlassComposer, ModelPicker, SettingChip, PermissionDock, QuestionDock"
        ) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                QueuedMessageBubble("and add e2e tests too", onSendNow: {}, onEdit: {}, onRemove: {})
                QueuedActionLine("Pause · PostgreSQL migration", onRemove: {})
                SuggestionList(
                    GallerySample.suggestions, selectedID: selectedSuggestion, onHighlight: { selectedSuggestion = $0 },
                    onSelect: { _ in }
                )
                .frame(width: Size.inspector)
                ActivityLine(phase: .receiving, elapsed: 103, detail: .received(684))
                ActivityLine(phase: .waiting, elapsed: 45, detail: .text("no answer"), isStalled: true)
                FailureLine("Message not sent", retry: {})
                GlassPill { ActivityLine(phase: .tool, elapsed: 80, detail: .text("Bash")) }
                ComposerSampleView(isRunning: false)
                PermissionDock(
                    "Allow this command?", subject: "npm install express-rate-limit",
                    actions: [
                        DockAction(id: "allow", title: "Allow", isPrimary: true, key: .return) {},
                        DockAction(id: "always", title: "Always") {},
                        DockAction(id: "deny", title: "Deny", key: .escape) {},
                    ])
                PermissionDock(
                    "Add 3 folders to the task?", groups: DockGroup.samples,
                    actions: [
                        DockAction(id: "allow", title: "Allow", isPrimary: true, key: .return) {},
                        DockAction(id: "deny", title: "Deny", key: .escape) {},
                    ])
                QuestionDockSample()
            }
        }
    }
}

#if os(macOS)
    /// The cards the agent shows: the chrome in each of its states, then the card of each element.
    struct GalleryCards: View {
        var body: some View {
            GalleryCardEntry("Card: shown, a tag and a header button") { width in
                GallerySample.card(.shown, header: GallerySample.timelineHeader, width: width)
            }
            GalleryCardEntry("Card: shown, the buttons of the agent") { width in
                GallerySample.card(
                    .shown, header: GallerySample.timelineHeader, actions: GallerySample.actions, width: width)
            }
            GalleryCardEntry("Card: waiting, its footer the decline then the answer") { width in
                GallerySample.card(GallerySample.refusing, buttons: GallerySample.approveButtons, width: width)
            }
            GalleryCardEntry("Card: waiting, an answer that cannot be undone") { width in
                GallerySample.card(GallerySample.cancelling, buttons: GallerySample.dangerButtons, width: width)
            }
            GalleryCardEntry("Card: waiting, its answer on its way") { width in
                GallerySample.card(
                    GallerySample.refusing, isSending: true, buttons: GallerySample.approveButtons, width: width)
            }
            GalleryCardEntry("Card: a fold and a row of buttons in its body") { width in
                GallerySample.controlsCard(width: width)
            }
            GalleryCardEntry("Card: answered, declined, cancelled and lost, folded") { width in
                GallerySample.settledCards(width: width)
            }
            GalleryCardEntry("Card: answered, opened") { width in
                GallerySample.card(.answered(summary: "Approved", time: "14:32"), isOpen: true, width: width)
            }
            GalleryCardEntry("Card: a body SwiftUI draws, its poster until activated") { width in
                GallerySample.slotCard(width: width)
            }
            GalleryCardImage()
            GalleryCardCompare()
            GalleryCardRecording()
            GalleryCardFilePreview()
            GalleryCardView()
            GalleryCardMetrics()
            GalleryCardChart()
            GalleryCardTable()
            GalleryCardDiagram()
            GalleryCardCodeTour()
            GalleryCardDiff()
            GalleryCardTimeline()
            GalleryCardApproval()
            GalleryCardChoice()
            GalleryCardForm()
            GalleryCardAnnotation()
            GalleryCardDeck()
            GalleryCardSummary()
            GalleryCardOpen()
        }
    }

    /// GalleryCardEntry is a card of the gallery: its title, then the card drawn as the conversation
    /// draws it, at the width of the conversation of a chat.
    struct GalleryCardEntry: View {
        /// The width of the conversation of a chat of the default width.
        static var width: CGFloat { Size.chat - Spacing.chatSide * 2 }
        /// The width of the previews of a card, its padding around it.
        static var previewWidth: CGFloat { width + Spacing.l * 2 }

        let title: String
        let layout: (CGFloat) -> RowLayout

        init(_ title: String, layout: @escaping (CGFloat) -> RowLayout) {
            self.title = title
            self.layout = layout
        }

        var body: some View {
            GalleryItem(title) {
                DrawnPreview(width: Self.width, layout: layout)
            }
        }
    }

    extension GallerySample {
        static let approvalHeader = CardHeader(symbol: .shield, title: "Push the branch and open the pull request?")

        static let timelineHeader = CardHeader(
            symbol: .clock, title: "Incident of December 3", tag: "18 min",
            trailing: [CardHeaderButton(symbol: .copy, command: "card/copy", label: "Copy")])

        /// A card that waits, declined by "Refuse…", which asks why.
        static var refusing: CardDisplayState { .waiting(decline: .refuse(locale: .current)) }

        /// A card that waits, declined at once by "Cancel".
        static var cancelling: CardDisplayState { .waiting(decline: .cancel(locale: .current)) }

        /// The button that approves, as an approval card draws it.
        static var approveButtons: [CardFooterButton] {
            ConversationLayouts.approvalButtons(ApprovalCardContent(details: []), locale: .current)
        }

        /// The button that approves an action that cannot be undone, named after its verb.
        static var dangerButtons: [CardFooterButton] {
            ConversationLayouts.approvalButtons(
                ApprovalCardContent(details: [], destructive: true, verb: .delete), locale: .current)
        }

        /// The buttons the agent put on a card, whose click sends it a message.
        static let actions = [
            CardFooterButton(title: "Open the runbook", command: CardCommand.act("runbook"), style: .secondary)
        ]

        /// A card of the gallery in a state, its body the details of a push, then its command in a
        /// well.
        static func card(
            _ state: CardDisplayState, header: CardHeader = approvalHeader, isOpen: Bool = false,
            isSending: Bool = false, buttons: [CardFooterButton] = [], actions: [CardFooterButton] = [], width: CGFloat
        ) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: state, isOpen: isOpen, isSending: isSending, buttons: buttons,
                actions: actions, width: width, locale: .current
            ) { inner in
                var body = CardBody.keyValues(
                    [
                        ("Branch", "feat/idle-compaction", mono: true), ("Commits", "4", mono: false),
                        ("Into", "main", mono: true),
                    ], width: inner)
                let commandWidth = ConversationLayouts.wellBodyWidth(inner)
                let command = TextBlock(
                    NativeText.label("git push -u origin feat/idle-compaction", style: .mono), width: commandWidth)
                let well = CardBody.well(
                    RowLayout(
                        width: commandWidth, height: command.size.height,
                        items: [.text(command, origin: .zero, clip: nil)]), width: inner)
                body.append(well.offset(down: body.height + Spacing.s))
                body.height += Spacing.s + well.height
                return body
            }
        }

        /// The lines the settled cards fold into, one under the other.
        static func settledCards(width: CGFloat) -> RowLayout {
            let states: [CardDisplayState] = [
                .answered(summary: "Approved", time: "14:32"),
                .declined(comment: "keep chore/deps, I am not done with it", time: "14:35"),
                .cancelled(time: "14:40"), .lost(time: "14:41"),
            ]
            var result = RowLayout(width: width, height: 0)
            for state in states {
                if result.height > 0 { result.height += Spacing.s }
                let line = card(state, buttons: approveButtons, width: width)
                result.append(line.offset(down: result.height))
                result.height += line.height
            }
            return result
        }

        /// A card whose body SwiftUI draws, as a form, showing its drawn poster; it sends with a fixed
        /// "Send".
        static func slotCard(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .card, title: "Settings of the new connector"), state: cancelling,
                isOpen: false, isSending: false,
                buttons: [CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary)], actions: [],
                width: width, locale: .current
            ) { inner in
                let poster = CardBody.keyValues(
                    [("Name", "Linear", mono: false), ("Poll every", "5 min", mono: false)], width: inner)
                return CardBody.slot(
                    entryID: "gallery", height: poster.height, poster: poster, isActive: false,
                    activateLabel: "Fill in", width: inner)
            }
        }

        /// A card that waits on a choice: a text the fold under it opens, its options a row of
        /// buttons, and its "Send" disabled until the user chose.
        static func controlsCard(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .card, title: "Which layout for the settings?"),
                state: .waiting(decline: .dismiss(locale: .current)), isOpen: false, isSending: false,
                buttons: [
                    CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary, isEnabled: false)
                ], actions: [], width: width, locale: .current
            ) { inner in
                var body = CardBody.text("Compared on the 24 settings pages:", width: inner)
                let fold = CardBody.fold(
                    shown: 8, total: 24, unit: .rows, isOpen: false, command: "card/gallery/fold", width: inner,
                    locale: .current)
                body.append(fold.offset(down: body.height))
                body.height += fold.height + Spacing.s
                let options = ["A sidebar of sections", "Tabs at the top", "One long page"].enumerated().map {
                    CardFooterButton(title: $1, command: "card/gallery/option/\($0)", style: .secondary)
                }
                let row = CardBody.buttons(options, width: inner)
                body.append(row.offset(down: body.height))
                body.height += row.height
                return body
            }
        }
    }
#endif
