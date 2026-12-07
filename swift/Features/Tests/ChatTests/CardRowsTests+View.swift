import DesignSystem
import Foundation
import ModuleViews
import Testing

@testable import Chat
@testable import Kit

/// The view card: the components of the catalogue it carries mapped onto the view of the design
/// system, what it hides as the inspector hides it, its buttons and its folded lists.
extension CardRowsTests {
    /// The card of the fixture of the card shots: a migration, its tables folded past five.
    static func viewFixture() throws -> Hubloo_V1_Card {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Cards/view.json")
        return try Hubloo_V1_Card(jsonUTF8Data: Data(contentsOf: url))
    }

    /// A node of a view of the first catalogue.
    static func node(_ component: Hubloo_V1_View.OneOf_Component, version: Int32 = 1) -> Hubloo_V1_View {
        .with {
            $0.componentVersion = version
            $0.component = component
        }
    }

    /// A row of a view.
    static func viewRow(
        _ text: String, status: Hubloo_V1_StatusKind = .unspecified, symbol: String = ""
    ) -> Hubloo_V1_View {
        node(
            .row(
                .with {
                    $0.text = text
                    $0.status = status
                    $0.symbol = symbol
                }))
    }

    /// A view card whose view is the stack of nodes.
    static func viewCard(_ nodes: [Hubloo_V1_View]) -> Hubloo_V1_Card {
        var card = migration
        card.view = .with { $0.view = node(.stack(.with { $0.children = nodes })) }
        return card
    }

    @Test func aViewMapsTheComponentsOfTheCatalogueOntoTheDesignSystem() throws {
        let content = try #require(CardRows.viewContent(try Self.viewFixture().view))

        #expect(content.nodes.count == 3, "the root stack is the card")
        guard case .section(let tables) = content.nodes[0], case .folded(let list) = tables.children[1],
            case .columns(let tiles) = content.nodes[1], case .link(let plan) = content.nodes[2]
        else {
            Issue.record("not the migration: \(content.nodes)")
            return
        }
        #expect(tables.title == "Tables" && tables.trailing == "34 / 120" && tables.link == nil)
        #expect(tables.children[0] == .progress(ViewCardContent.Progress(label: "Copied", fraction: 0.28)))
        #expect(list.visibleCount == 5 && list.moreLabel == nil && list.children.count == 7)
        #expect(
            list.children[2]
                == .row(
                    ViewCardContent.Row(text: "events", mono: true, leading: .status(.working), value: "2.1M of 9.8M")))
        #expect(
            list.children[3]
                == .row(ViewCardContent.Row(text: "workspaces", mono: true, muted: true, leading: .status(.pending))))
        #expect(tiles.divided)
        #expect(tiles.children.first == .tile(ViewCardContent.Tile(label: "Rows copied", value: "3.4", unit: "M")))
        let address = try #require(URL(string: "https://wiki.example.com/migrations/postgres"))
        #expect(plan == ViewCardContent.Link(label: "Migration plan", url: address))
    }

    @Test func aViewKeepsItsTonesItsSymbolsGreyAndTheInspectorsLinkLabels() throws {
        let tones: [(ModuleTone, ViewTone)] = [
            (.secondary, .secondary), (.accent, .accent), (.success, .success), (.warning, .warning),
            (.danger, .danger), (.merged, .merged),
        ]
        #expect(tones.map(\.0) == ModuleTone.allCases, "every tone of the catalogue")
        #expect(tones.map(\.1) == ViewTone.allCases, "every tone of the card")
        for (read, drawn) in tones {
            #expect(CardRows.viewTone(read) == drawn, "\(read)")
        }
        let toned = try #require(
            ModuleNode(
                Self.node(
                    .row(
                        .with {
                            $0.text = "main"
                            $0.symbol = "arrow.triangle.branch"
                            $0.symbolTone = .success
                            $0.trailingValue = "ahead"
                            $0.trailingTone = .danger
                            $0.trailingDiff = .with { $0.added = 3 }
                        }))))
        #expect(
            CardRows.viewNode(toned)
                == .row(
                    ViewCardContent.Row(
                        text: "main", leading: .symbol(.branch), value: "ahead", valueTone: .danger,
                        diff: ViewCardContent.Diff(added: 3, removed: 0))),
            "a symbol of a card stays grey")
        let elsewhere = try #require(
            ModuleNode(
                Self.node(
                    .externalLink(
                        .with {
                            $0.label = "See github.com/acme/app"
                            $0.url = "https://example.com/app"
                        }))))
        guard case .link(let link) = CardRows.viewNode(elsewhere) else {
            Issue.record("no link")
            return
        }
        #expect(
            link.label == "See github.com/acme/app (example.com)",
            "a label naming another site says where the link leads, as in the inspector")
    }

    @Test func aViewHidesWhatTheInspectorHides() throws {
        let button = Self.node(.actionButton(.with { $0.label = "Drop the table" }))
        let later = Self.viewRow("From a later catalogue")
        var newer = later
        newer.componentVersion = ModuleCatalogue.version + 1
        let card = Self.viewCard([
            Self.viewRow("users", status: .succeeded, symbol: "folder"),
            Self.viewRow("A state of a later service", status: .UNRECOGNIZED(42), symbol: "folder"),
            Self.viewRow("A symbol no row draws", symbol: "trash"),
            button, newer, Self.node(.section(.with { $0.children = [button] })),
            Self.node(.diffStats(.with { $0.added = 0 })), Self.node(.externalLink(.with { $0.label = "Nowhere" })),
            Self.node(.statusIcon(.with { $0.kind = .UNRECOGNIZED(42) })),
            Self.node(.collapsibleList(.with { $0.children = [Self.viewRow("a")] })),
            Self.node(
                .progressRow(
                    .with {
                        $0.label = "Over"
                        $0.fraction = 4
                    })),
        ])

        let content = try #require(CardRows.viewContent(card.view))

        #expect(
            content.nodes == [
                .row(ViewCardContent.Row(text: "users", leading: .status(.done))),
                .row(ViewCardContent.Row(text: "A state of a later service", leading: .symbol(.folder))),
                .row(ViewCardContent.Row(text: "A symbol no row draws")),
                .folded(ViewCardContent.FoldedList(visibleCount: 5, children: [.row(ViewCardContent.Row(text: "a"))])),
                .progress(ViewCardContent.Progress(label: "Over", fraction: 1)),
            ])

        let hidden = Self.viewCard([button, newer])
        #expect(CardRows.viewContent(hidden.view) == nil, "nothing left to draw")
        let laid = cardLayout(hidden)
        #expect(texts(laid) == ["PostgreSQL migration", "Tables: 28%", "Pause", "Drop the table"], "its fallback")
        #expect(CardRows.viewContent(Hubloo_V1_ViewCard()) == nil)
        let alone = Hubloo_V1_ViewCard.with { $0.view = Self.viewRow("Alone") }
        #expect(CardRows.viewContent(alone)?.nodes == [.row(ViewCardContent.Row(text: "Alone"))], "a root of one node")
    }

    @Test func aViewCardDrawsItsViewAndItsButtonsAndFoldsItsLists() async throws {
        let card = try Self.viewFixture()
        let entry = Self.entry(card)

        let laid = cardLayout(card)

        #expect(texts(laid).contains("PostgreSQL migration") && texts(laid).contains("events"))
        #expect(!texts(laid).contains(card.fallbackText), "its view, not its fallback")
        #expect(!texts(laid).contains("audit_log"), "folded past five")
        #expect(hit(CardCommand.act("pause"), in: laid)?.label == "Pause", "its button sends its message")
        let fold = try #require(hit(ConversationLayouts.viewFoldCommand(0), in: laid))
        #expect(fold.label == "2 more" && fold.isExpanded == false)
        #expect(laid.spokenText.contains("Finished, users, 1.2M rows"))

        let (model, _) = model()
        await model.perform(card: ConversationLayouts.viewFoldCommand(0), on: entry)
        let unfolded = model.cardState(entry.id)
        #expect(CardRows.viewUnfolded(unfolded) == [0])
        let open = cardLayout(card, state: unfolded)
        #expect(texts(open).contains("audit_log"))
        #expect(hit(ConversationLayouts.viewFoldCommand(0), in: open)?.isExpanded == true)

        await model.perform(card: ConversationLayouts.viewFoldCommand(0), on: entry)
        #expect(model.cardState(entry.id) == CardRowState(), "folded again")
        await model.perform(card: ConversationLayouts.viewFoldPrefix + "x", on: entry)
        await model.perform(card: "card/view/other", on: entry)
        #expect(model.cardState(entry.id) == CardRowState(), "a command it does not know changes nothing")
        #expect(commands.cards.isEmpty, "folding sends nothing to the agent")
    }
}
