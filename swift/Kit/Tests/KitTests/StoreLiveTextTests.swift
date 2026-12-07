import Foundation
import Testing

@testable import Kit

extension StoreTests {
    @Test func aPageKeepsTheLiveTextItsItemLacks() async throws {
        let store = await storeWithSession()
        store.apply(itemEvent(2, item("itm_1", at: 1)), from: "m1")
        store.apply(delta("Hel", at: 0), from: "m1")
        store.apply(delta("lo", at: 3), from: "m1")
        store.flushLive()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1)]))

        try await store.loadItems(for: "ses_1")

        #expect(store.liveState(for: "ses_1").text["itm_1"] == "Hello")
        await store.disconnect(machine: "m1")
    }

    @Test func aPageHoldingPartOfTheLiveTextLeavesTheRest() async throws {
        let store = await storeWithSession()
        store.apply(delta("Hello", at: 0), from: "m1")
        store.flushLive()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1, text: "Hel")]))

        try await store.loadItems(for: "ses_1")
        #expect(store.liveState(for: "ses_1").text["itm_1"] == "lo")
        store.apply(delta(" world", at: 5), from: "m1")
        store.flushLive()

        #expect(store.liveState(for: "ses_1").text["itm_1"] == "lo world")
        await store.disconnect(machine: "m1")
    }

    @Test func showsTheTextStreamedOnceAPageGivesWhatCameBefore() async throws {
        let store = await storeWithSession()
        store.apply(delta(" world", at: 5), from: "m1")
        store.flushLive()
        #expect(store.liveState(for: "ses_1").text["itm_1"] == nil)
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1, text: "Hello")]))

        try await store.loadItems(for: "ses_1")

        #expect(store.liveState(for: "ses_1").text["itm_1"] == " world")
        await store.disconnect(machine: "m1")
    }

    @Test func aDeltaPastTheTextHeldWaitsForTheItem() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1)]))
        try await store.loadItems(for: "ses_1")

        store.apply(delta("lo", at: 3), from: "m1")
        store.flushLive()
        #expect(store.liveState(for: "ses_1").text["itm_1"] == nil)
        store.apply(itemEvent(2, item("itm_1", at: 1, text: "Hel")), from: "m1")

        #expect(store.liveState(for: "ses_1").text["itm_1"] == "lo")
        await store.disconnect(machine: "m1")
    }

    @Test func showsOnlyWhatADeltaBringsPastTheTextHeld() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([]))
        try await store.loadItems(for: "ses_1")
        store.apply(itemEvent(2, item("itm_1", at: 1, text: "Hello")), from: "m1")

        store.apply(delta("llo!", at: 2), from: "m1")
        store.flushLive()

        #expect(store.liveState(for: "ses_1").text["itm_1"] == "!")
        await store.disconnect(machine: "m1")
    }
}
