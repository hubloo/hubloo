#if os(macOS)
    import SwiftUI

    /// GalleryCardCodeTour is the code tour card of the gallery, which `code_tour` shows: how a card
    /// that asks waits for its answer, on its third step, then with the list of its steps shown.
    struct GalleryCardCodeTour: View {
        var body: some View {
            GalleryCardEntry("CodeTourCard (code_tour)", layout: Self.layout)
            GalleryCardEntry("CodeTourCard (code_tour), steps", layout: Self.steps)
        }

        /// The card as the conversation draws it, on its third step.
        static func layout(width: CGFloat) -> RowLayout {
            card(CodeTourCardContent(steps: tour, current: 2), width: width)
        }

        /// The card with the list of its steps shown.
        static func steps(width: CGFloat) -> RowLayout {
            card(CodeTourCardContent(steps: tour, current: 2, showsSteps: true), width: width)
        }

        private static func card(_ content: CodeTourCardContent, width: CGFloat) -> RowLayout {
            let header = CardHeader(
                symbol: .codeTour, title: "How a card waits for its answer",
                tag: ConversationLayouts.codeTourTag(content, locale: .current),
                trailing: ConversationLayouts.codeTourButtons(content, locale: .current))
            return ConversationLayouts.card(
                header: header, state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.codeTourBody(content, width: $0, locale: .current) }
        }

        /// The steps, from the tool to the wait it resolves.
        static let tour: [CodeTourCardContent.Step] = [
            .init(
                title: "A kind that asks makes a tool that waits", path: "internal/card/tool.go", startLine: 16,
                endLine: 22,
                note: "AsTool looks at the kind once: a kind that also replies to answers becomes a tool that waits "
                    + "for the user.",
                lines: [
                    "// Asking, the tool waits for the answer of the user and returns what the kind replies; "
                        + "such a tool",
                    "// is an agenttools.Waiting that waits for the user.",
                    "func AsTool[In any](k Kind[In], cards Cards) agenttools.Tool {",
                    "\tbase := kindTool[In]{kind: k, cards: cards, tool: k.Tool()}",
                    "\tif asking, ok := k.(Asking[In]); ok {",
                    "\t\treturn &askTool[In]{kindTool: base, asking: asking}",
                    "\t}",
                    "\treturn &showTool[In]{kindTool: base}",
                    "}",
                    "",
                    "// kindTool is what the tools of every kind share: their description, and the draft of a call.",
                ], firstLine: 14, opensFile: true),
            .init(
                title: "The tool refuses a key, then asks", path: "internal/card/tool.go", startLine: 102,
                endLine: 113,
                note: "A card that asks never takes a key, so no later card replaces it while the agent waits.",
                lines: [
                    "\t\treturn agenttools.Result{}, err",
                    "\t}",
                    "\t// A key would let a later card replace this one while the agent waits for its answer.",
                    "\tif d.Key != \"\" {",
                    "\t\treturn agenttools.Result{}, fmt.Errorf(\"%w: a card that asks takes no key\", "
                        + "agenttools.ErrInvalidInput)",
                    "\t}",
                    "\tcheck := func(a *hubloov1.CardAnswer) error {",
                    "\t\t_, err := t.asking.Reply(ctx, asked, a)",
                    "\t\treturn err",
                    "\t}",
                    "\tc, err := t.cards.Ask(ctx, inv, d, check)",
                    "\tif err != nil {",
                    "\t\treturn agenttools.Result{}, fmt.Errorf(\"ask the user: %w\", err)",
                    "\t}",
                    "\tout, err := t.reply(ctx, c)",
                    "\tif err != nil {",
                ], firstLine: 100, opensFile: true),
            .init(
                title: "The answer is checked before the wait ends", path: "internal/card/waits.go",
                startLine: 83, endLine: 93,
                note: "The check of the kind runs outside the lock. An answer it refuses goes back to the app, and "
                    + "the card keeps waiting.",
                lines: [
                    "\t\treturn ErrCardNotWaiting",
                    "\t}",
                    "\t_, typed := o.Answer.GetAnswer().(*hubloov1.CardAnswer_Text)",
                    "\tif o.State == hubloov1.CardState_CARD_STATE_ANSWERED && !typed && pending.check != nil {",
                    "\t\t// The check runs unlocked: it is the code of a kind, and the waits of every session share",
                    "\t\t// the lock.",
                    "\t\tif err := pending.check(o.Answer); err != nil {",
                    "\t\t\tif errors.Is(err, ErrInvalidAnswer) {",
                    "\t\t\t\treturn err",
                    "\t\t\t}",
                    "\t\t\treturn fmt.Errorf(\"%w: %s\", ErrInvalidAnswer, err.Error())",
                    "\t\t}",
                    "\t}",
                    "\tw.mu.Lock()",
                    "\tdefer w.mu.Unlock()",
                ], firstLine: 81, opensFile: true),
            .init(
                title: "The outcome reaches the tool", path: "internal/card/waits.go", startLine: 96, endLine: 102,
                note: "The channel holds one outcome, so Resolve never blocks on a tool that stopped listening.",
                lines: [
                    "\tw.mu.Lock()",
                    "\tdefer w.mu.Unlock()",
                    "\t// The card may have ended, or waited again, while the check ran.",
                    "\tif w.sessions[sessionID][cardID] != pending {",
                    "\t\treturn ErrCardNotWaiting",
                    "\t}",
                    "\tw.remove(sessionID, cardID)",
                    "\tpending.outcome <- o",
                    "\treturn nil",
                    "}",
                    "",
                ], firstLine: 94, opensFile: true),
        ]
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCodeTour.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCodeTour.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
