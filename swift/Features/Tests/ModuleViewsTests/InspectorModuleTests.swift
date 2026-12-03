import DesignSystem
import Kit
import Testing

@testable import ModuleViews

@Suite struct InspectorModuleTests {
    private func block(_ title: String) -> Hubloo_V1_View {
        ProtoView.section(title, [ProtoView.row { $0.text = title }])
    }

    @Test func ordersTheBlocksAsTheServiceSays() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("commits", order: 70, block("Commits")),
            ProtoView.state("context", order: 10, block("Contexte")),
            ProtoView.state("git", order: 50, block("Git")),
        ])
        #expect(blocks.map(\.moduleID) == ["context", "git", "commits"])
    }

    @Test func breaksATieOfOrderByModule() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("zeta", order: 1, block("Z")),
            ProtoView.state("alpha", order: 1, block("A")),
        ])
        #expect(blocks.map(\.moduleID) == ["alpha", "zeta"])
    }

    @Test func dropsAModuleWithoutView() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("git", order: 50, nil), ProtoView.state("ci", order: 60, block("CI")),
        ])
        #expect(blocks.map(\.moduleID) == ["ci"])
    }

    @Test func dropsAModuleWhoseViewHasNothingToDraw() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("git", order: 50, ProtoView.section("Git", [])),
            ProtoView.state("future", order: 1, block("Plus tard").withVersion(ModuleCatalogue.version + 1)),
            ProtoView.state("blank", order: 2, Hubloo_V1_View()),
        ])
        #expect(blocks.isEmpty)
    }

    @Test func dropsAStateWithoutModule() {
        #expect(InspectorModule.blocks([ProtoView.state("", order: 1, block("?"))]).isEmpty)
    }

    @Test func keepsTheHighestVersionOfAModule() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("git", order: 50, version: 3, block("v3")),
            ProtoView.state("git", order: 50, version: 5, block("v5")),
            ProtoView.state("git", order: 50, version: 4, block("v4")),
        ])
        #expect(blocks.count == 1)
        #expect(blocks.first?.version == 5)
        #expect(blocks.first?.root == ModuleNode(block("v5")))
    }

    @Test func letsAnEmptyLaterVersionRemoveTheBlock() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("agents", order: 30, version: 1, block("Agents")),
            ProtoView.state("agents", order: 30, version: 2, nil),
        ])
        #expect(blocks.isEmpty)
    }

    @Test func movesABlockWhenALaterVersionChangesItsOrder() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("git", order: 50, version: 1, block("Git")),
            ProtoView.state("ci", order: 60, version: 1, block("CI")),
            ProtoView.state("git", order: 70, version: 2, block("Git")),
        ])
        #expect(blocks.map(\.moduleID) == ["ci", "git"])
    }

    @Test func keepsTheBlocksOfEachSessionApart() {
        var other = ProtoView.state("git", order: 50, block("Git"))
        other.sessionID = "ses_other"
        let blocks = InspectorModule.blocks([ProtoView.state("git", order: 50, block("Git")), other])
        #expect(Set(blocks.map(\.id)) == ["ses_preview/git", "ses_other/git"])
    }

    @Test func keepsWhatTheStateSays() throws {
        let block = try #require(
            InspectorModule.blocks([ProtoView.state("ci", order: 60, version: 9, block("CI"))]).first)
        #expect(block.moduleID == "ci")
        #expect(block.sessionID == "ses_preview")
        #expect(block.version == 9)
        #expect(block.order == 60)
        #expect(block.id == "ses_preview/ci")
    }

    @Test func bindsAButtonToItsModuleAndSession() throws {
        let view = ProtoView.section("Git", [ProtoView.button("push", "Pousser", style: .primary)])
        let block = try #require(InspectorModule.blocks([ProtoView.state("git", order: 50, view)]).first)
        guard case .section(let section) = block.root, case .actionButton(let button) = section.children.first else {
            Issue.record("expected a section holding a button")
            return
        }
        #expect(block.action(button) == ModuleAction(sessionID: "ses_preview", moduleID: "git", actionID: "push"))
    }

    @MainActor @Test func showsTheStateOfAMachineInItsBlockAlone() {
        let blocks = InspectorModule.blocks([
            ProtoView.state("context", order: 10, block("Context")),
            ProtoView.state(InspectorModule.machineID, order: 30, block("Machine")),
        ])
        let view = InspectorModulesView(blocks, machineStatus: .offline)
        #expect(blocks.map(view.status(of:)) == [nil, .offline])
        #expect(blocks.map(InspectorModulesView(blocks).status(of:)) == [nil, nil])
    }
}
