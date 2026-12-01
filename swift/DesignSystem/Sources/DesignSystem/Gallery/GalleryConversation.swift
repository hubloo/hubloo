import SwiftUI

/// A tool call of the gallery.
struct GalleryCall: Identifiable {
    let id: Int
    let content: ToolRowContent
}

/// The contents of the chat of the gallery, parsed once like the app parses them, off the views.
enum GallerySample {
    static let calls = [
        GalleryCall(id: 1, content: ToolRowContent(kind: .read, subject: "4 fichiers lus")),
        GalleryCall(id: 2, content: ToolRowContent(kind: .search, subject: "authenticate", count: "14", mono: true)),
        GalleryCall(id: 3, content: ToolRowContent(kind: .command, subject: "npm test", mono: true, result: .failed)),
        GalleryCall(
            id: 4, content: ToolRowContent(kind: .command, subject: "npm run build", mono: true, result: .succeeded)),
    ]

    static let text = InlineMarkdown.parse(
        "Je regarde d'abord comment l'auth est faite **aujourd'hui** dans `users.ts`.")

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
        "1. Ajouter `express-rate-limit`\n2. Limiter /login à 5 essais\n3. Tester le cas limite")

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
        Suggestion(id: "review", symbol: .terminal, name: "/review", detail: "Relire la branche"),
        Suggestion(id: "file", symbol: .document, name: "users.ts", detail: "src/routes"),
    ]
}

/// The chat.
struct GalleryChat: View {
    var body: some View {
        GalleryItem("UserBubble, AgentText, ToolRow, ChipDetail, LongOutput, FileCard, AgentGroupBlock") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                UserBubble("Passe l'auth des routes en middleware et ajoute les tests") { _ in }
                AgentText(GallerySample.text)
                VStack(alignment: .leading, spacing: Spacing.xxxs) {
                    ForEach(GallerySample.calls) { call in
                        ToolRow(call.content, isOpen: call.id == 1) {
                        } detail: {
                            ChipDetail {
                                DetailLine("src/routes/users.ts", symbol: .document, value: "88 lignes")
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
                    "3 sous-agents en parallèle",
                    agents: [
                        SubagentSummary(id: "1", name: "Sécurité", task: "audite les routes", status: .working),
                        SubagentSummary(id: "2", name: "Doc", task: "README mis à jour", status: .done),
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
                EditableTitle("Auth en middleware") { _ in }
                Breadcrumb(parent: "Auth en middleware", current: "Explore") {}
                AgentMessage(GallerySample.markdown)
            }
        }
        GalleryItem("CompactionMarker") {
            CompactionMarker("Conversation compactée", isOpen: true) {
            } summary: {
                Text("1. Passer l’auth en middleware.\n2. Les tests passent.").textStyle(.text)
            }
        }
    }
}

/// The composer.
struct GalleryComposer: View {
    @State private var selectedSuggestion: Suggestion.ID? = "file"

    var body: some View {
        GalleryItem(
            "QueuedMessageBubble, SuggestionList, ActivityLine, FailureLine, GlassComposer, SettingChip, PermissionDock, QuestionDock"
        ) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                QueuedMessageBubble("et ajoute aussi des tests e2e", onSendNow: {}, onCancel: {})
                SuggestionList(
                    GallerySample.suggestions, selectedID: selectedSuggestion, onHighlight: { selectedSuggestion = $0 },
                    onSelect: { _ in }
                )
                .frame(width: Size.inspector)
                ActivityLine(phase: .receiving, elapsed: 103, detail: .received(684))
                ActivityLine(phase: .waiting, elapsed: 45, detail: .text("aucune réponse"), isStalled: true)
                FailureLine("Message non envoyé", retry: {})
                ComposerSampleView(isRunning: false)
                PermissionDock(
                    "Autoriser cette commande ?", subject: "npm install express-rate-limit",
                    actions: [
                        DockAction(id: "allow", title: "Autoriser", isPrimary: true, key: .return) {},
                        DockAction(id: "always", title: "Toujours") {},
                        DockAction(id: "deny", title: "Refuser", key: .escape) {},
                    ])
                QuestionDockSample()
            }
        }
    }
}
