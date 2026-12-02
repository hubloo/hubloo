import DesignSystem
import Foundation
import Kit
import Testing

@testable import ModuleViews

/// The leaves, the lists and the stacks of the catalogue.
@Suite struct ModuleComponentTests {
    private let row = ProtoView.row { $0.text = "main" }
    private let plainRow = ModuleNode.row(ModuleRow(text: "main", mono: false, muted: false))

    @Test(arguments: [
        (Hubloo_V1_StatusKind.pending, ActivityStatus.pending), (.running, .working), (.succeeded, .done),
        (.failed, .failed), (.cancelled, .cancelled), (.skipped, .skipped), (.taskPending, .taskPending),
        (.taskActive, .taskActive), (.taskDone, .taskDone),
    ])
    func mapsEveryState(kind: Hubloo_V1_StatusKind, status: ActivityStatus) {
        #expect(ModuleNode(ProtoView.status(kind)) == .status(status))
    }

    @Test(arguments: [Hubloo_V1_StatusKind.unspecified, .UNRECOGNIZED(99)])
    func hidesAStatusIconWithoutAKnownState(kind: Hubloo_V1_StatusKind) {
        #expect(ModuleNode(ProtoView.status(kind)) == nil)
    }

    @Test func knowsEveryStateOfTheProtocol() {
        for kind in Hubloo_V1_StatusKind.allCases where kind != .unspecified {
            #expect(ActivityStatus(kind) != nil, "\(kind)")
        }
    }

    @Test(arguments: [
        (Hubloo_V1_Tone.secondary, ModuleTone.secondary), (.accent, .accent), (.success, .success),
        (.warning, .warning), (.danger, .danger), (.merged, .merged),
    ])
    func mapsEveryTone(tone: Hubloo_V1_Tone, expected: ModuleTone) {
        #expect(ModuleTone(tone) == expected)
    }

    @Test func knowsEveryToneOfTheProtocol() {
        for tone in Hubloo_V1_Tone.allCases where tone != .unspecified {
            #expect(ModuleTone(tone) != nil, "\(tone)")
        }
        #expect(ModuleTone(.unspecified) == nil)
    }

    @Test func colorsEachToneWithItsRoleInTheTheme() {
        let theme = Theme.standard
        #expect(ModuleTone.secondary.color(in: theme) == theme.textSecondary)
        #expect(ModuleTone.accent.color(in: theme) == theme.accent)
        #expect(ModuleTone.success.color(in: theme) == theme.success)
        #expect(ModuleTone.warning.color(in: theme) == theme.attention)
        #expect(ModuleTone.danger.color(in: theme) == theme.danger)
        #expect(ModuleTone.merged.color(in: theme) == theme.merged)
    }

    @Test(arguments: [
        (ModuleTone.secondary, TextTone.secondary), (.accent, .accent), (.success, .success), (.warning, .attention),
        (.danger, .danger), (.merged, .merged),
    ])
    func writesEachToneInItsTextColor(tone: ModuleTone, text: TextTone) {
        #expect(tone.textTone == text)
    }

    @Test func mapsAProgressRow() {
        #expect(
            ModuleNode(ProtoView.progressRow("Semaine", 0.38, value: "38 %"))
                == .progressRow(ModuleProgressRow(label: "Semaine", fraction: 0.38, value: "38 %")))
    }

    @Test(arguments: [
        (Hubloo_V1_Tone.warning, ModuleTone?.some(.warning)), (.danger, .danger), (.unspecified, nil),
        (.UNRECOGNIZED(9), nil),
    ])
    func mapsTheToneOfABar(tone: Hubloo_V1_Tone, expected: ModuleTone?) {
        #expect(
            ModuleNode(ProtoView.progressRow("Fable", 0.93, tone: tone))
                == .progressRow(ModuleProgressRow(label: "Fable", fraction: 0.93, tone: expected)))
    }

    @Test func letsTheDesignSystemWriteAnUnsetValue() {
        #expect(
            ModuleNode(ProtoView.progressRow("Semaine", 0.38))
                == .progressRow(ModuleProgressRow(label: "Semaine", fraction: 0.38)))
    }

    @Test(arguments: [(-0.5, 0.0), (1.7, 1.0), (Double.nan, 0.0), (Double.infinity, 1.0)])
    func clampsTheFraction(fraction: Double, expected: Double) {
        #expect(
            ModuleNode(ProtoView.progressRow("Semaine", fraction))
                == .progressRow(ModuleProgressRow(label: "Semaine", fraction: expected)))
    }

    @Test func hidesAProgressRowWithoutLabel() {
        #expect(ModuleNode(ProtoView.progressRow("", 0.5)) == nil)
    }

    @Test func mapsACollapsibleList() {
        let node = ModuleNode(ProtoView.list(visible: 3, more: "9 de plus", [row, row]))
        #expect(
            node
                == .collapsibleList(
                    ModuleCollapsibleList(visibleCount: 3, moreLabel: "9 de plus", children: [plainRow, plainRow])))
    }

    @Test(arguments: [Int32(0), -2])
    func showsTheDefaultCountWhenUnset(visible: Int32) {
        let node = ModuleNode(ProtoView.list(visible: visible, [row]))
        #expect(
            node
                == .collapsibleList(
                    ModuleCollapsibleList(visibleCount: ModuleCatalogue.defaultVisibleCount, children: [plainRow])))
    }

    @Test func hidesAnEmptyCollapsibleList() {
        #expect(ModuleNode(ProtoView.list(visible: 3, [])) == nil)
        #expect(ModuleNode(ProtoView.list(visible: 3, [ProtoView.status(.unspecified)])) == nil)
    }

    @Test func mapsDiffStats() {
        #expect(ModuleNode(ProtoView.diffStats(48, 24)) == .diffStats(ModuleDiffStats(added: 48, removed: 24)))
        #expect(ModuleNode(ProtoView.diffStats(0, 3)) == .diffStats(ModuleDiffStats(added: 0, removed: 3)))
        #expect(ModuleNode(ProtoView.diffStats(-4, 3)) == .diffStats(ModuleDiffStats(added: 0, removed: 3)))
    }

    @Test func hidesDiffStatsWithoutLines() {
        #expect(ModuleNode(ProtoView.diffStats(0, 0)) == nil)
        #expect(ModuleNode(ProtoView.diffStats(-1, -1)) == nil)
    }

    @Test func mapsATile() {
        #expect(
            ModuleNode(ProtoView.tile("Durée", "12", unit: "min"))
                == .tile(ModuleTile(label: "Durée", value: "12", unit: "min")))
        #expect(ModuleNode(ProtoView.tile("Durée", "1 h 05")) == .tile(ModuleTile(label: "Durée", value: "1 h 05")))
    }

    @Test(arguments: [(0.42, 0.42), (-1.0, 0.0), (3.0, 1.0), (Double.nan, 0.0)])
    func drawsTheBarOfATile(fraction: Double, expected: Double) {
        #expect(
            ModuleNode(ProtoView.tile("Contexte", "42", unit: "%", fraction: fraction))
                == .tile(ModuleTile(label: "Contexte", value: "42", unit: "%", fraction: expected)))
    }

    @Test func drawsATileWithAZeroBar() {
        #expect(
            ModuleNode(ProtoView.tile("Contexte", "0", unit: "%", fraction: 0))
                == .tile(ModuleTile(label: "Contexte", value: "0", unit: "%", fraction: 0)))
    }

    @Test func hidesATileWithoutValue() {
        #expect(ModuleNode(ProtoView.tile("Durée", "", unit: "min")) == nil)
    }

    @Test func mapsAnExternalLink() throws {
        let url = try #require(URL(string: "https://github.com/hubloo/api/actions"))
        #expect(
            ModuleNode(ProtoView.link(url.absoluteString, label: "Exécutions"))
                == .externalLink(ModuleExternalLink(url: url, label: "Exécutions")))
        #expect(
            ModuleNode(ProtoView.link(url.absoluteString))
                == .externalLink(ModuleExternalLink(url: url, label: url.absoluteString)))
    }

    @Test(arguments: [
        ("Exécutions", "Exécutions"),
        ("  ", "https://github.com/hubloo/api/actions"),
        ("v1.2", "v1.2"),
        ("README.md", "README.md"),
        ("main.go", "main.go"),
        ("evil.example", "evil.example"),
        ("github.com/hubloo/api", "github.com/hubloo/api"),
        ("https://GitHub.com/other", "https://GitHub.com/other"),
        ("https://evil.example/hubloo", "https://evil.example/hubloo (github.com)"),
        ("evil.example/hubloo/api", "evil.example/hubloo/api (github.com)"),
        ("Open evil.example/hubloo", "Open evil.example/hubloo (github.com)"),
        ("Open github.com/hubloo", "Open github.com/hubloo"),
        ("http://", "http:// (github.com)"),
    ])
    func showsTheHostOfALinkLabelledWithAnotherAddress(label: String, shown: String) throws {
        let url = try #require(URL(string: "https://github.com/hubloo/api/actions"))
        #expect(
            ModuleNode(ProtoView.link(url.absoluteString, label: label))
                == .externalLink(ModuleExternalLink(url: url, label: shown)))
    }

    @Test func hidesALinkThatIsNotAWebPage() {
        #expect(ModuleNode(ProtoView.link("file:///tmp/x", label: "Fichier")) == nil)
    }

    @Test(arguments: [
        (Hubloo_V1_ActionButtonStyle.primary, ActionButtonStyle.primary), (.secondary, .secondary),
        (.destructive, .destructive), (.unspecified, .secondary), (.UNRECOGNIZED(12), .secondary),
    ])
    func mapsAnActionButton(style: Hubloo_V1_ActionButtonStyle, expected: ActionButtonStyle) {
        #expect(
            ModuleNode(ProtoView.button("push", "Pousser", style: style))
                == .actionButton(ModuleActionButton(actionID: "push", label: "Pousser", style: expected)))
    }

    @Test func mapsTheDisabledStateAndTheQuestionOfAButton() {
        let node = ModuleNode(
            ProtoView.button(
                "discard", "Supprimer", style: .destructive, disabled: true, confirm: "Supprimer le worktree ?"))
        #expect(
            node
                == .actionButton(
                    ModuleActionButton(
                        actionID: "discard", label: "Supprimer", style: .destructive, disabled: true,
                        confirm: "Supprimer le worktree ?")))
    }

    @Test func decidesWhatAClickDoes() {
        let run = ModuleActionButton(actionID: "push", label: "Pousser", style: .primary)
        #expect(run.tap == .run)
        var ask = run
        ask.confirm = "Pousser la branche ?"
        #expect(ask.tap == .ask(Confirmation("Pousser la branche ?", action: "Pousser")))
        var disabled = ask
        disabled.disabled = true
        #expect(disabled.tap == .ignore)
    }

    @Test func asksInRedBeforeADestructiveAction() {
        let discard = ModuleActionButton(
            actionID: "discard", label: "Supprimer", style: .destructive, confirm: "Supprimer le worktree ?")
        #expect(discard.tap == .ask(Confirmation("Supprimer le worktree ?", action: "Supprimer", isDestructive: true)))
    }

    @Test func hidesAnActionButtonWithoutActionOrLabel() {
        #expect(ModuleNode(ProtoView.button("", "Pousser")) == nil)
        #expect(ModuleNode(ProtoView.button("push", "")) == nil)
    }

    @Test func mapsStacks() {
        #expect(ModuleNode(ProtoView.stack([row])) == .stack([plainRow]))
        #expect(
            ModuleNode(ProtoView.hStack(divided: true, [row]))
                == .hStack(ModuleHStack(children: [plainRow], divided: true)))
        #expect(ModuleNode(ProtoView.hStack([row])) == .hStack(ModuleHStack(children: [plainRow], divided: false)))
    }

    @Test func hidesEmptyStacks() {
        #expect(ModuleNode(ProtoView.stack([])) == nil)
        #expect(ModuleNode(ProtoView.hStack([ProtoView.tile("Durée", "")])) == nil)
    }

    @Test func prunesHiddenNodesAtEveryDepth() {
        let tree = ProtoView.section(
            "Racine",
            [
                ProtoView.stack([
                    ProtoView.hStack([ProtoView.list(visible: 1, [ProtoView.section("Vide", [])])]),
                    ProtoView.stack([ProtoView.diffStats(0, 0)]),
                ]),
                ProtoView.stack([ProtoView.hStack([ProtoView.list(visible: 1, [row, row.withVersion(5)])])]),
            ])
        let expected = ModuleNode.section(
            ModuleSection(
                title: "Racine",
                children: [
                    .stack([
                        .hStack(
                            ModuleHStack(
                                children: [
                                    .collapsibleList(ModuleCollapsibleList(visibleCount: 1, children: [plainRow]))
                                ],
                                divided: false))
                    ])
                ]))
        #expect(ModuleNode(tree) == expected)
    }

    @Test func hidesATreeWithNothingToDraw() {
        let tree = ProtoView.section("Racine", [ProtoView.stack([ProtoView.hStack([ProtoView.section("", [])])])])
        #expect(ModuleNode(tree) == nil)
    }

    @Test func mapsTheSectionsOfTheBuiltInModules() {
        let blocks = InspectorModule.blocks(ModuleSamples.states)
        #expect(
            blocks.map(\.moduleID) == [
                "context", "limits", "machine", "agents", "background", "tasks", "git", "ci", "commits",
            ])
    }
}
