import AppKit
import Composer
import DesignSystem
import FeatureCore
import Testing

@testable import Chat
@testable import Kit

/// The rows that come into a conversation shown, offscreen and without a window: a message of the
/// user pending then taken, a message waiting in the queue then taken, the items of the agent after
/// a compaction. Each is laid out as it comes and stands at the height of its layout, so that no
/// row draws over the rows under it nor shows empty.
@MainActor
@Suite struct TranscriptRowsComeTests {
    /// A conversation of the given items in a view of 900 points, its controller in step with its
    /// model.
    private func conversation(_ id: String, items: [Hubloo_V1_Item]) -> (TranscriptTableController, Store) {
        let session = PreviewFixtures.session(id, "Rows", cwd: "/repo", state: .waiting)
        let store = Store(
            snapshot: StoreSnapshot(
                machines: ["m": .init(sessions: [session], items: [id: items], itemScopes: [id: .main])]),
            flushInterval: .zero)
        let model = ChatModel(sessionID: id, store: store, commands: NoCommands())
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        return (controller, store)
    }

    /// The rows not laid out, or not at the height of their layout.
    private func misplaced(_ controller: TranscriptTableController) -> [String] {
        controller.rows.enumerated().compactMap { index, row in
            guard let info = controller.infos[row.id] else { return "\(row.id) is not laid out" }
            let height = controller.document.frame(of: index).height
            return height == info.height + controller.rowGap ? nil : "\(row.id) stands \(height) for \(info.height)"
        }
    }

    private func item(_ id: String, _ session: String, at position: Int64, _ fill: (inout Hubloo_V1_Item) -> Void)
        -> Hubloo_V1_Item
    {
        var item = Hubloo_V1_Item()
        item.id = id
        item.sessionID = session
        item.position = position
        fill(&item)
        return item
    }

    private func user(_ id: String, _ session: String, at position: Int64, client: String, queued: Bool = false)
        -> Hubloo_V1_Item
    {
        item(id, session, at: position) {
            $0.userMessage = .with {
                $0.text = "Peux-tu écrire du Markdown, pour voir comment il rend dans l'application ?"
                $0.clientMessageID = client
                $0.queued = queued
            }
        }
    }

    private func text(_ id: String, _ session: String, at position: Int64) -> Hubloo_V1_Item {
        item(id, session, at: position) {
            $0.agentText = .with { $0.text = "# Titre\n\nUn paragraphe.\n\n- Un\n- Deux\n- Trois" }
        }
    }

    @Test func aMessageSentIsLaidOutPendingThenTaken() {
        let (controller, store) = conversation(
            "ses_come_sent", items: [text("itm_come_sent_1", "ses_come_sent", at: 1)])
        #expect(misplaced(controller).isEmpty, "opened")

        store.pending["ses_come_sent", default: []].append(
            PendingMessage(clientMessageID: "cmsg_come_sent", sessionID: "ses_come_sent", text: "Salut", images: []))
        controller.apply()
        #expect(misplaced(controller).isEmpty, "pending")

        store.apply(user("itm_come_sent_2", "ses_come_sent", at: 2, client: "cmsg_come_sent"))
        controller.apply()
        #expect(controller.rows.contains { $0.id == "itm_come_sent_2" })
        #expect(misplaced(controller).isEmpty, "taken")

        store.apply(
            item("itm_come_sent_3", "ses_come_sent", at: 3) {
                $0.toolCall = .with {
                    $0.name = "Bash"
                    $0.toolUseID = "toolu_come_sent"
                    $0.status = .running
                    $0.inputJson = #"{"command":"swift test"}"#
                }
            })
        controller.apply()
        #expect(misplaced(controller).isEmpty, "a command runs")
    }

    /// A row laid out for the first time gives the document its height, whatever change brings it.
    @Test func aRowLaidOutForTheFirstTimeGivesItsHeight() throws {
        let session = "ses_come_first"
        let (controller, _) = conversation(session, items: [text("itm_come_first_1", session, at: 1)])
        let index = try #require(controller.rows.firstIndex { $0.id == "itm_come_first_1" })
        controller.infos["itm_come_first_1"] = nil

        let heights = controller.layOut([index], of: controller.rows, snapshot: controller.snapshot())

        let info = try #require(controller.infos["itm_come_first_1"])
        #expect(heights.contains { $0.0 == index && $0.1 == info.height + controller.rowGap })
    }

    @Test func aMessageWaitingIsLaidOutThenTaken() {
        let session = "ses_come_queued"
        let (controller, store) = conversation(session, items: [text("itm_come_queued_1", session, at: 1)])
        store.apply(user("itm_come_queued_2", session, at: 2, client: "cmsg_come_queued", queued: true))
        controller.apply()
        #expect(misplaced(controller).isEmpty, "waiting")

        store.apply(text("itm_come_queued_3", session, at: 3))
        store.apply(user("itm_come_queued_2", session, at: 2, client: "cmsg_come_queued"))
        controller.apply()
        #expect(controller.rows.contains { $0.id == "itm_come_queued_2" })
        #expect(misplaced(controller).isEmpty, "taken")
    }

    @Test func aMessageSentAfterACompactionShows() {
        let session = "ses_come_compacted"
        let compaction = item("itm_come_compacted_2", session, at: 2) {
            $0.notice = .with {
                $0.kind = .compacted
                $0.summary = "Résumé"
            }
        }
        let (controller, store) = conversation(
            session, items: [text("itm_come_compacted_1", session, at: 1), compaction])
        store.apply(user("itm_come_compacted_3", session, at: 3, client: "cmsg_come_compacted"))
        controller.apply()
        #expect(controller.rows.contains { $0.id == "itm_come_compacted_3" })
        #expect(misplaced(controller).isEmpty)
    }
}
