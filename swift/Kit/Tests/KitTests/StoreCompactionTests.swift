import Foundation
import Testing

@testable import Kit

/// compactionItem is the notice of a compaction of the conversation of ses_1.
private func compactionItem(_ id: String, at position: Int64, summary: String) -> Hubloo_V1_Item {
    .with {
        $0.id = id
        $0.sessionID = "ses_1"
        $0.position = position
        $0.notice = .with {
            $0.kind = .compacted
            $0.summary = summary
        }
    }
}

extension StoreTests {
    @Test func aCompactionKeepsTheItemsBeforeItAndAddsItsNotice() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1), item("itm_2", at: 2)]))
        try await store.loadItems(for: "ses_1")

        store.apply(itemEvent(2, userItem("itm_3", at: 3, clientMessageID: "msg_compact")), from: "m1")
        store.apply(itemEvent(3, compactionItem("itm_4", at: 4, summary: "")), from: "m1")
        store.apply(itemEvent(4, compactionItem("itm_4", at: 4, summary: "1. L'auth est en middleware.")), from: "m1")

        let items = try #require(store.items(for: "ses_1"))
        #expect(items.map(\.id) == ["itm_1", "itm_2", "itm_3", "itm_4"])
        #expect(items.last?.notice.summary == "1. L'auth est en middleware.")
        await store.disconnect(machine: "m1")
    }
}
