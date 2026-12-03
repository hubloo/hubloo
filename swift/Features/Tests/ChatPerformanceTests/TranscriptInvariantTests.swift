import AppKit
import DesignSystem
import FeatureTesting
import Kit
import SwiftProtobuf
import XCTest

@testable import Chat

/// Conversations of every shape, opened in a window, then lived as the app lives them: a message
/// sent, pending then taken, the agent answering with tools and text, a compaction, older pages,
/// a resize, a zoom, a message waiting in the queue then taken, a jump to rows far from the view.
/// After each step, once the conversation rests, what the reader sees must hold
/// (ChatHarness.invariantProblems): every row laid out and placed at the height of its layout, one
/// under the other, each showing its own drawing within its own frame, every message once, a short
/// conversation at the top. They run in every build, and in
/// release with make test-swift-release, where the app runs.
@MainActor
final class TranscriptInvariantTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            ChatHarness.closeAll()
            Zoom.apply(.actualSize)
        }
    }

    // MARK: - The shapes

    func testAShortChatTakesAMessageSentAndTheAnswerInTheirPlace() {
        let harness = open("ses_short", items: [user("salut", at: 1), text("Re-salut ! On reprend ?", at: 2)])
        harness.assertInvariants("opened")
        harness.live(send: "Peux-tu écrire du Markdown, pour voir comment il rend ?")
        harness.liveAnswer()
        XCTAssertEqual(harness.document?.ids.first, "itm_short_1", "the first message stays the first row")
    }

    func testAnEmptyChatShowsItsFirstMessageAtTheTop() {
        let harness = open("ses_empty", items: [])
        harness.assertInvariants("opened")
        let sent = harness.live(send: "Bonjour")
        XCTAssertEqual(harness.document?.ids.first, sent, "the first message is the first row")
        harness.liveAnswer()
        harness.live(send: "Et ensuite ?")
    }

    func testAMessageSentAfterACompactionShows() {
        var items = [user("Commence", at: 1), text("D'accord.", at: 2), tool("Bash", at: 3), text("Fait.", at: 4)]
        items.append(compaction(at: 5))
        let harness = open("ses_compacted", items: items)
        harness.assertInvariants("opened")
        harness.live(send: "Et maintenant ?")
        harness.liveAnswer()
        harness.live(send: "Encore une fois")
    }

    func testALongSessionHoldsThroughPagesResizeZoomAndTheQueue() {
        let synthetic = SyntheticSession(id: "ses_invariants", itemCount: 600, endsWithLongAnswer: true)
        let harness = ChatHarness(session: synthetic.session, items: synthetic.items, pageSize: 100)
        harness.open(size: ChatHarness.wideWindow)
        harness.assertInvariants("opened")
        harness.live(send: "Et les tests ?")
        harness.liveAnswer()

        // The older pages, one at a time as the reader reaches them.
        var pages = 0
        let hasOlderRows = {
            harness.store.hasOlderItems(for: synthetic.session.id, scope: .main)
                || harness.controller?.hidden.isEmpty == false
        }
        while hasOlderRows(), pages < 40 {
            _ = harness.scroll(by: -100_000, frames: 1)
            harness.assertInvariants("page \(pages)")
            pages += 1
        }
        XCTAssertFalse(harness.store.hasOlderItems(for: synthetic.session.id, scope: .main), "every page came")

        _ = harness.resize(step: 40, span: 400, frames: 8)
        harness.assertInvariants("resized")
        for zoom in [Zoom(percent: 150), Zoom(percent: 85), .actualSize] {
            _ = harness.zoom(to: zoom)
            harness.assertInvariants("zoomed to \(zoom.percent) %")
        }

        // A message waiting in the queue while the agent works, then taken.
        _ = harness.scroll(by: 1_000_000, frames: 1)
        let queued = harness.push {
            $0.id = "itm_invariants_queued"
            $0.userMessage = .with {
                $0.text = "Ajoute aussi la documentation."
                $0.clientMessageID = "cmsg_invariants_queued"
                $0.queued = true
            }
        }
        harness.waitForItem("itm_invariants_queued")
        harness.assertInvariants("a message waits in the queue")
        harness.push(tool("Read", at: 0, id: "itm_invariants_read"))
        harness.waitForItem("itm_invariants_read")
        harness.assertInvariants("the agent works while a message waits")
        harness.update {
            $0.id = "itm_invariants_queued"
            $0.position = queued
            $0.userMessage = .with {
                $0.text = "Ajoute aussi la documentation."
                $0.clientMessageID = "cmsg_invariants_queued"
            }
        }
        runMainLoop { harness.model.rows.allSatisfy { if case .queued = $0 { false } else { true } } }
        harness.assertInvariants("the agent took the message waiting")
        harness.liveAnswer()
    }

    func testRowsAJumpBringsIntoViewShowTheirOwnDrawingWithinTheirFrame() throws {
        // Short answers, with a long one every thirty: a jump to a long one far from the view, as
        // to an anchor, brings it into view in a canvas taken back from a short row, which draws on
        // the spot the bands the short row did not have.
        var items: [Hubloo_V1_Item] = []
        let long = (1...40).map { "\($0). Une étape de la réponse, assez longue pour tenir sa ligne." }
            .joined(separator: "\n")
        for position in Int64(1)...360 {
            items.append(text(position % 30 == 0 ? long : "Étape \(position) faite.", at: position))
        }
        let harness = open("ses_jump", items: items, pageSize: 1_000)
        harness.assertInvariants("opened")
        let controller = try XCTUnwrap(harness.controller)
        // The reader leaves the bottom, which would otherwise take the view back.
        _ = harness.scroll(by: -400, frames: 1)
        harness.assertInvariants("up from the bottom")
        for position in [60, 330, 30, 240, 120, 360] {
            controller.restore(.init(id: "itm_jump_\(position)", offset: 0))
            harness.assertInvariants("jumped to the long answer \(position)")
        }
    }

    // MARK: - Helpers

    private func open(_ sessionID: String, items: [Hubloo_V1_Item], pageSize: Int = 100) -> ChatHarness {
        let session = Hubloo_V1_Session.with {
            $0.id = sessionID
            $0.title = "Invariants"
            $0.state = .waiting
        }
        let harness = ChatHarness(
            session: session,
            items: items.map { item in
                var item = item
                item.sessionID = sessionID
                item.id = item.id.replacingOccurrences(of: "itm_", with: "itm_\(sessionID.dropFirst(4))_")
                return item
            }, pageSize: pageSize)
        harness.open(size: ChatHarness.wideWindow)
        return harness
    }

    private func user(_ text: String, at position: Int64) -> Hubloo_V1_Item {
        .with {
            $0.id = "itm_\(position)"
            $0.position = position
            $0.userMessage = .with {
                $0.text = text
                $0.clientMessageID = "cmsg_\(position)"
            }
        }
    }

    private func text(_ text: String, at position: Int64) -> Hubloo_V1_Item {
        .with {
            $0.id = "itm_\(position)"
            $0.position = position
            $0.agentText = .with { $0.text = text }
        }
    }

    private func tool(_ name: String, at position: Int64, id: String? = nil) -> Hubloo_V1_Item {
        .with {
            $0.id = id ?? "itm_\(position)"
            $0.position = position
            $0.toolCall = .with {
                $0.name = name
                $0.toolUseID = "toolu_\($0.name)_\(position)"
                $0.status = .succeeded
                $0.inputJson = #"{"command":"swift test","file_path":"/repo/Sources/App.swift"}"#
                $0.output = "ok"
            }
        }
    }

    private func compaction(at position: Int64) -> Hubloo_V1_Item {
        .with {
            $0.id = "itm_\(position)"
            $0.position = position
            $0.notice = .with {
                $0.kind = .compacted
                $0.summary = "La conversation a été résumée."
            }
        }
    }
}

extension ChatHarness {
    /// A long answer of the agent in Markdown: headings, lists, a quote, a table and code.
    static let markdownAnswer = """
        Voici un échantillon des éléments Markdown courants.

        # Titre de niveau 1
        ## Titre de niveau 2
        ### Titre de niveau 3

        Un paragraphe avec du **gras**, de l'*italique*, du ~~barré~~ et du `code en ligne`.

        > Une citation.
        >> Et une citation imbriquée.

        - Élément simple
        - Élément avec **mise en forme**
          - Sous-élément

        1. Premier
        2. Deuxième

        | Outil | Version |
        | --- | --- |
        | J-Link | 9.40 |

        ```swift
        let value = compute(input, with: options)
        print(value)
        ```
        """

    /// Sends text as the user does from the composer, checks the conversation with the message
    /// pending, then makes the service take it; returns the id of its item.
    @discardableResult
    func live(send text: String) -> String {
        model.composer.text = text
        Task { await model.composer.submit() }
        runMainLoop { !store.pendingMessages(for: sessionID).isEmpty }
        let pending = store.pendingMessages(for: sessionID)
        XCTAssertEqual(pending.count, 1, "the message is pending")
        assertInvariants("“\(text)” pending")
        let id = "itm_sent_\(appended + 1)"
        push {
            $0.id = id
            $0.userMessage = .with {
                $0.text = text
                $0.clientMessageID = pending.first?.clientMessageID ?? ""
            }
        }
        waitForItem(id)
        runMainLoop { store.pendingMessages(for: sessionID).isEmpty }
        assertInvariants("“\(text)” taken")
        return id
    }

    /// Makes the agent answer as it does live: a command running then done, a long text, the end
    /// of its turn; checks the conversation after each.
    func liveAnswer() {
        let number = appended + 1
        let callID = "itm_call_\(number)"
        var call = Hubloo_V1_ToolCall.with {
            $0.name = "Bash"
            $0.toolUseID = "toolu_\(number)"
            $0.status = .running
            $0.inputJson = #"{"command":"swift test"}"#
            // Running for a minute: its line writes its clock while the invariants are checked.
            $0.startTime = Google_Protobuf_Timestamp(date: Date.now.addingTimeInterval(-65))
        }
        let position = push {
            $0.id = callID
            $0.toolCall = call
        }
        waitForItem(callID)
        assertInvariants("a command runs")
        call.status = .succeeded
        call.output = "Test run with 12 tests passed."
        update {
            $0.id = callID
            $0.position = position
            $0.toolCall = call
        }
        runMainLoop {
            (store.items(for: sessionID, scope: .main) ?? []).contains {
                $0.id == callID && $0.toolCall.status == .succeeded
            }
        }
        assertInvariants("the command is done")
        let textID = "itm_text_\(number)"
        push {
            $0.id = textID
            $0.agentText = .with { $0.text = Self.markdownAnswer }
        }
        waitForItem(textID)
        assertInvariants("the agent answered")
        let endID = "itm_end_\(number)"
        push {
            $0.id = endID
            $0.turnEnded = .init()
        }
        waitForItem(endID)
        assertInvariants("the turn ended")
    }

    /// Pushes item as it is, at a new position after those pushed before.
    @discardableResult
    func push(_ item: Hubloo_V1_Item) -> Int64 {
        push { pushed in
            let position = pushed.position
            pushed = item
            pushed.sessionID = sessionID
            pushed.position = position
        }
    }

    /// Pushes a new state of an item already pushed, at the position it has.
    func update(_ fill: (inout Hubloo_V1_Item) -> Void) {
        appended += 1
        var item = Hubloo_V1_Item()
        item.sessionID = sessionID
        fill(&item)
        stream.connection.pushItem(item, seq: Int64(appended))
    }

    /// Runs the main actor until the store holds the item id.
    func waitForItem(_ id: String) {
        runMainLoop { (store.items(for: sessionID, scope: .main) ?? []).contains { $0.id == id } }
        XCTAssertTrue(
            (store.items(for: sessionID, scope: .main) ?? []).contains { $0.id == id }, "the store holds \(id)")
    }
}
