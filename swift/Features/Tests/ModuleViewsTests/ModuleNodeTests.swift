import DesignSystem
import Foundation
import Kit
import Testing

@testable import ModuleViews

/// The versions, the unknown components, the sections and the rows.
@Suite struct ModuleNodeTests {
    private let row = ProtoView.row { $0.text = "main" }
    private let plainRow = ModuleNode.row(ModuleRow(text: "main", mono: false, muted: false))

    @Test func drawsANodeOfTheKnownVersion() {
        #expect(ModuleNode(row) == plainRow)
    }

    @Test func drawsANodeWithoutVersionAsTheFirstOne() {
        #expect(ModuleNode(row.withVersion(0)) == plainRow)
    }

    @Test func hidesANodeOfALaterVersion() {
        #expect(ModuleNode(row.withVersion(ModuleCatalogue.version + 1)) == nil)
    }

    @Test func hidesANodeWithoutComponent() {
        #expect(ModuleNode(Hubloo_V1_View()) == nil)
    }

    @Test func hidesAComponentUnknownToTheApp() throws {
        // component_version = 1, then a varint in field 99, a component a later catalogue added.
        let view = try Hubloo_V1_View(serializedBytes: Data([0x08, 0x01, 0x98, 0x06, 0x01]))
        #expect(view.component == nil)
        #expect(ModuleNode(view) == nil)
    }

    @Test func hidesAnUnknownChildAndKeepsItsSiblings() {
        let section = ProtoView.section("Git", [row.withVersion(9), row])
        #expect(ModuleNode(section) == .section(ModuleSection(title: "Git", children: [plainRow])))
    }

    @Test func mapsASection() {
        let node = ModuleNode(ProtoView.section("Limites", trailing: "reset lun. 9 h", [row]))
        #expect(node == .section(ModuleSection(title: "Limites", trailingText: "reset lun. 9 h", children: [plainRow])))
    }

    @Test func linksASectionToAWebPage() throws {
        let url = try #require(URL(string: "https://github.com/hubloo/api/actions"))
        let node = ModuleNode(ProtoView.section("GitHub Actions", link: url.absoluteString, [row]))
        #expect(node == .section(ModuleSection(title: "GitHub Actions", link: url, children: [plainRow])))
    }

    @Test(arguments: ["file:///tmp", "hubloo://x", "/runs"])
    func dropsTheLinkOfASectionThatIsNotAWebPage(link: String) {
        let node = ModuleNode(ProtoView.section("CI", link: link, [row]))
        #expect(node == .section(ModuleSection(title: "CI", children: [plainRow])))
    }

    @Test func keepsASectionWithoutTitle() {
        #expect(ModuleNode(ProtoView.section("", [row])) == .section(ModuleSection(children: [plainRow])))
    }

    @Test func hidesAnEmptySection() {
        #expect(ModuleNode(ProtoView.section("Git", [])) == nil)
    }

    @Test func hidesASectionWhoseChildrenAreAllHidden() {
        #expect(ModuleNode(ProtoView.section("Git", [ProtoView.row { _ in }, ProtoView.diffStats(0, 0)])) == nil)
    }

    @Test func mapsEveryPropertyOfARow() throws {
        let view = ProtoView.row {
            $0.symbol = "arrow.triangle.pull"
            $0.symbolTone = .merged
            $0.text = "Auth en middleware"
            $0.mono = true
            $0.muted = true
            $0.code = "a1b2c3d"
            $0.trailingValue = "#142"
            $0.trailingTone = .danger
            $0.trailingDiff = ProtoView.diff(48, 24)
            $0.link = "https://github.com/hubloo/api/pull/142"
        }
        let pull = try symbol("arrow.triangle.pull")
        let expected = ModuleRow(
            text: "Auth en middleware", code: "a1b2c3d", mono: true, muted: true,
            leading: .symbol(pull, tone: .merged), trailingValue: "#142",
            trailingTone: .danger, trailingDiff: ModuleDiffStats(added: 48, removed: 24),
            link: URL(string: "https://github.com/hubloo/api/pull/142"))
        #expect(ModuleNode(view) == .row(expected))
    }

    @Test func keepsTheTimeOfARunningRowGoing() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let view = ProtoView.row {
            $0.text = "Sécurité"
            $0.trailingValue = "2 min"
            $0.trailingSince = .init(date: start)
        }
        guard case .row(let row) = try #require(ModuleNode(view)) else {
            Issue.record("not a row")
            return
        }
        #expect(row.trailingSince == start)
        #expect(row.trailingText(at: start.addingTimeInterval(12 * 60 + 30)) == "12 min")
    }

    @Test func keepsTheWholeTextOfARowForItsTooltip() throws {
        let command = "cat > notes.md <<EOF\nhello\nEOF"
        let view = ProtoView.row {
            $0.status = .running
            $0.text = "cat > notes.md <<EOF"
            $0.mono = true
            $0.tooltip = command
        }
        guard case .row(let row) = try #require(ModuleNode(view)) else {
            Issue.record("not a row")
            return
        }
        #expect(row.tooltip == command)
        #expect(row.text == "cat > notes.md <<EOF")
    }

    @Test func leavesARowWithoutTooltipWhenItsTextIsWhole() throws {
        guard case .row(let row) = try #require(ModuleNode(ProtoView.row { $0.text = "make watch" })) else {
            Issue.record("not a row")
            return
        }
        #expect(row.tooltip == nil)
    }

    @Test func writesTheValueOfARowThatCountsNothing() {
        let row = ModuleRow(text: "main", mono: false, muted: false, trailingValue: "↑3")
        #expect(row.trailingText(at: .now) == "↑3")
    }

    @Test func keepsARowOfACodeAlone() {
        let node = ModuleNode(ProtoView.row { $0.code = "a1b2c3d" })
        #expect(node == .row(ModuleRow(text: "", code: "a1b2c3d", mono: false, muted: false)))
    }

    @Test func hidesARowWithoutTextNorCode() {
        #expect(ModuleNode(ProtoView.row { $0.symbol = "folder" }) == nil)
    }

    @Test func drawsTheStateInPlaceOfTheSymbol() {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "e2e"
                $0.symbol = "folder"
                $0.status = .failed
            })
        #expect(leading(of: node) == .status(.failed))
    }

    @Test func fallsBackToTheSymbolForAnUnknownState() throws {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "e2e"
                $0.symbol = "folder"
                $0.status = .UNRECOGNIZED(42)
            })
        let folder = try symbol("folder")
        #expect(leading(of: node) == .symbol(folder, tone: nil))
    }

    @Test func leavesTheIconEmptyForAnUnknownSymbol() {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "e2e"
                $0.symbol = "star.fill"
                $0.symbolTone = .accent
            })
        #expect(leading(of: node) == nil)
    }

    @Test func keepsTheDefaultColorForAnUnknownTone() throws {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "main"
                $0.symbol = "folder"
                $0.symbolTone = .UNRECOGNIZED(42)
                $0.trailingValue = "↑3"
                $0.trailingTone = .UNRECOGNIZED(7)
            })
        guard case .row(let row) = node else {
            Issue.record("expected a row")
            return
        }
        let folder = try symbol("folder")
        #expect(row.leading == .symbol(folder, tone: nil))
        #expect(row.trailingValue == "↑3")
        #expect(row.trailingTone == nil)
    }

    @Test func dropsAnEmptyTrailingDiff() {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "auth"
                $0.trailingDiff = ProtoView.diff(0, 0)
            })
        #expect(node == .row(ModuleRow(text: "auth", mono: false, muted: false)))
    }

    @Test(arguments: [
        "javascript:alert(1)", "file:///etc/passwd", "hubloo://open", "/relative/path", "https://", "", "not a url",
    ])
    func dropsALinkThatIsNotAWebPage(link: String) {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "PR"
                $0.link = link
            })
        #expect(node == .row(ModuleRow(text: "PR", mono: false, muted: false)))
    }

    @Test(arguments: ["http://example.com", "https://github.com/hubloo/api/pull/1", "HTTPS://GITHUB.COM/a"])
    func keepsAWebLink(link: String) {
        let node = ModuleNode(
            ProtoView.row {
                $0.text = "PR"
                $0.link = link
            })
        guard case .row(let row) = node else {
            Issue.record("expected a row")
            return
        }
        #expect(row.link?.absoluteString == link)
    }

    private func symbol(_ name: String) throws -> Symbol {
        try #require(Symbol(moduleName: name))
    }

    private func leading(of node: ModuleNode?) -> ModuleRowLeading? {
        guard case .row(let row) = node else { return nil }
        return row.leading
    }
}
