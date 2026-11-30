import Foundation
import Testing

@testable import Kit

/// resetEvent is the event of an import that rewrote the items of sessionID.
private func resetEvent(_ seq: Int64, of sessionID: String) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.session = session(sessionID)
            $0.itemsReset = true
        })
}

extension StoreTests {
    @Test func readsTheItemsOfASessionAgainWhenTheyAreReset() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1), item("itm_2", at: 2)]))
        try await store.loadItems(for: "ses_1")
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_9", at: 1)]))

        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        store.apply(resetEvent(3, of: "ses_1"), from: "m1")

        await eventually("the items read again") { store.items(for: "ses_1")?.map(\.id) == ["itm_9"] }
        #expect(store.items(for: "ses_2") == nil)
        await store.disconnect(machine: "m1")
    }
}
