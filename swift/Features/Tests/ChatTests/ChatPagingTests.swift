import Composer
import FeatureCore
import FeatureTesting
import Foundation
import Synchronization
import Testing

@testable import Chat
@testable import Kit

/// FailureSwitch makes the pages of the service fail while it is on.
private final class FailureSwitch: Sendable {
    private let state = Mutex(false)

    var isOn: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

private struct Unreachable: Error {}

/// The pages of a conversation as the reader scrolls back, and the text the agent streams.
@MainActor
@Suite struct ChatPagingTests {
    private func item(_ id: String, at position: Int64) -> Hubloo_V1_Item {
        .with {
            $0.id = id
            $0.sessionID = "ses_1"
            $0.position = position
            $0.agentText = .with { $0.text = id }
        }
    }

    @Test func theOlderPagesLoadUntilTheFirstAndSurviveAFailure() async {
        let transport = FakeTransport()
        let failing = FailureSwitch()
        let latest = [item("itm_3", at: 3), item("itm_4", at: 4)]
        let older = [item("itm_1", at: 1), item("itm_2", at: 2)]
        transport.on("GET", "/v1/sessions/ses_1/items") { request in
            if failing.isOn { throw Unreachable() }
            let isOlder = request.path.contains("before=3")
            return Hubloo_V1_ListItemsResponse.with {
                $0.items = isOlder ? older : latest
                $0.hasMore_p = !isOlder
            }
        }
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [session])
        let model = ChatModel(sessionID: "ses_1", store: store, commands: NoCommands())
        await model.load()
        #expect(model.hasOlderItems)

        failing.isOn = true
        await model.loadOlder()
        #expect(model.hasOlderItems, "a page that failed is offered again")
        #expect(store.items(for: "ses_1", scope: .main)?.map(\.id) == ["itm_3", "itm_4"])

        failing.isOn = false
        await model.loadOlder()
        #expect(!model.hasOlderItems)
        #expect(store.items(for: "ses_1", scope: .main)?.map(\.id) == ["itm_1", "itm_2", "itm_3", "itm_4"])
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func theRowsBuiltPageByPageAreThoseOfTheWholeConversation() async throws {
        let synthetic = SyntheticSession(id: "ses_1", itemCount: 700)
        // The chat pages the items of the session's own agent, those the service answers it.
        let items = synthetic.items.filter { $0.agentID.isEmpty }
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions/ses_1/items") { request in
            let before =
                URLComponents(string: request.path)?.queryItems?.first { $0.name == "before" }
                .flatMap { Int64($0.value ?? "") } ?? 0
            let older = before > 0 ? items.filter { $0.position < before } : items
            return Hubloo_V1_ListItemsResponse.with {
                $0.items = Array(older.suffix(100))
                $0.hasMore_p = older.count > 100
            }
        }
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [session])
        let model = ChatModel(sessionID: "ses_1", store: store, commands: NoCommands())
        await model.load()
        // Each page comes before the rows built, which are built again from the first message of
        // the user alone: they match the rows of all the items held, built whole.
        while model.hasOlderItems {
            _ = model.rows
            await model.loadOlder()
            #expect(Array(model.rows) == TranscriptBuilder().rows(for: store.items(for: "ses_1", scope: .main) ?? []))
        }
        #expect(store.items(for: "ses_1", scope: .main)?.count == items.count)
        // Items appended after the last message of the user rebuild the rows from it alone.
        for index in 0..<5 {
            var item = Hubloo_V1_Item()
            item.id = "itm_new_\(index)"
            item.sessionID = "ses_1"
            item.position = Int64(items.count + index + 1)
            item.toolCall = .with {
                $0.name = "Read"
                $0.toolUseID = "toolu_new_\(index)"
            }
            store.apply(item)
            #expect(Array(model.rows) == TranscriptBuilder().rows(for: store.items(for: "ses_1", scope: .main) ?? []))
        }
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func aRowReadsTheTextStreamedIntoItsItem() {
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .working)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: ["ses_1": []])]),
            flushInterval: .zero)
        let model = ChatModel(sessionID: "ses_1", store: store, commands: NoCommands())
        #expect(model.liveText(of: "itm_1").isEmpty)

        for (text, offset) in [("Bon", 0), ("jour", 3)] {
            store.apply(
                .live(
                    .with {
                        $0.sessionID = "ses_1"
                        $0.textDelta = .with {
                            $0.itemID = "itm_1"
                            $0.text = text
                            $0.offset = Int64(offset)
                        }
                    }), from: "m")
        }
        store.flushLive()

        #expect(model.liveText(of: "itm_1") == "Bonjour")
        #expect(model.liveText(of: "itm_2").isEmpty)
    }
}
