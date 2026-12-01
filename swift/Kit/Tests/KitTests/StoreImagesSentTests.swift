import Foundation
import Testing

@testable import Kit

/// The images of a message sent while the agent works, kept until its agent takes it.
extension StoreTests {
    @Test func keepsTheImagesOfAMessageUntilItsAgentTakesIt() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())
        let image = MessageImage(mediaType: "image/png", data: Data([1]), width: 1, height: 1, preview: Data([2]))
        try await store.sendMessage("ses_1", text: "un", images: [image])

        // The message waits in the queue, then the agent takes it.
        store.apply(Self.message("msg_1", queued: true))
        #expect(store.imagesSent.count == 1)
        store.apply(Self.message("msg_1", queued: false))

        #expect(store.takeImagesSent("ses_1", clientMessageID: "msg_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func givesTheImagesOfAMessageWaitingOnce() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())
        let image = MessageImage(mediaType: "image/png", data: Data([1]), width: 1, height: 1, preview: Data([2]))
        try await store.sendMessage("ses_1", text: "un", images: [image])
        store.apply(Self.message("msg_1", queued: true))

        #expect(store.takeImagesSent("ses_1", clientMessageID: "msg_1") == [image])
        #expect(store.takeImagesSent("ses_1", clientMessageID: "msg_1").isEmpty, "taken once")
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheImagesOfAFewMessagesAtMost() {
        var kept = ImagesSent()
        let image = MessageImage(mediaType: "image/png", data: Data([1]), width: 1, height: 1, preview: Data([2]))
        kept.keep([], of: "none")
        for index in 0...ImagesSent.limit { kept.keep([image], of: "msg_\(index)") }

        #expect(kept.count == ImagesSent.limit)
        #expect(kept.take("msg_0").isEmpty, "the oldest is let go")
        #expect(kept.take("msg_\(ImagesSent.limit)") == [image])
        #expect(kept.take("none").isEmpty)
    }

    /// The item of the message clientMessageID of ses_1, waiting in the queue when queued.
    private static func message(_ clientMessageID: String, queued: Bool) -> Hubloo_V1_Item {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(clientMessageID)"
        item.sessionID = "ses_1"
        item.position = 1
        item.userMessage = .with {
            $0.clientMessageID = clientMessageID
            $0.queued = queued
        }
        return item
    }
}
