import Foundation
import Kit
import Testing

@testable import ModuleViews

/// The block of what the agent runs in the background, as the service sends it.
@Suite struct ModuleBackgroundTests {
    @Test func mapsTheBlockOfTheBackgroundTasksAsTheServiceSendsIt() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let script = "cat > notes.md <<EOF\nhello\nEOF"
        let block = ProtoView.section(
            "Arrière-plan",
            [
                ProtoView.row {
                    $0.status = .running
                    $0.text = "npm run dev"
                    $0.mono = true
                    $0.trailingValue = "3 min"
                    $0.trailingSince = .init(date: start)
                },
                ProtoView.row {
                    $0.status = .failed
                    $0.text = "cat > notes.md <<EOF"
                    $0.mono = true
                    $0.tooltip = script
                    $0.trailingValue = "2 min"
                },
                ProtoView.row {
                    $0.status = .cancelled
                    $0.text = "Watch the deploy"
                },
            ])
        let expected = ModuleNode.section(
            ModuleSection(
                title: "Arrière-plan",
                children: [
                    .row(
                        ModuleRow(
                            text: "npm run dev", mono: true, muted: false, leading: .status(.working),
                            trailingValue: "3 min", trailingSince: start)),
                    .row(
                        ModuleRow(
                            text: "cat > notes.md <<EOF", mono: true, muted: false, leading: .status(.failed),
                            trailingValue: "2 min", tooltip: script)),
                    .row(ModuleRow(text: "Watch the deploy", mono: false, muted: false, leading: .status(.cancelled))),
                ]))
        #expect(ModuleNode(block) == expected)
    }
}
