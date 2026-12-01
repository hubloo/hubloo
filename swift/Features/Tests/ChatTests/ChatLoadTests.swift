import Composer
import FeatureCore
import FeatureTesting
import Kit
import Testing

@testable import Chat

@MainActor
@Suite struct ChatLoadTests {
    @Test func aFailedLoadIsOfferedAgainAndClearsOnceItLoads() async {
        let transport = FakeTransport()
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [session])
        let model = ChatModel(sessionID: "ses_1", store: store, outbox: ComposerOutbox(), commands: NoCommands())

        await model.load()
        #expect(model.loadFailed, "the service did not answer the items")

        transport.on("GET", "/v1/sessions/ses_1/items", answer: Hubloo_V1_ListItemsResponse())
        await model.load()
        #expect(!model.loadFailed)
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func anArchivedSessionTheStoreDoesNotHoldIsReadAsItOpens() async {
        let transport = FakeTransport()
        var archived = PreviewFixtures.session("ses_old", "Import", cwd: "/repo", state: .done)
        archived.archived = true
        transport.on("GET", "/v1/sessions/ses_old", answer: Hubloo_V1_GetSessionResponse.with { $0.session = archived })
        transport.on("GET", "/v1/sessions/ses_old/items", answer: Hubloo_V1_ListItemsResponse())
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport)
        let model = ChatModel(sessionID: "ses_old", store: store, outbox: ComposerOutbox(), commands: NoCommands())

        await model.load()

        #expect(!model.loadFailed)
        #expect(store.session("ses_old")?.archived == true)
        #expect(model.title == "Import")
        await store.disconnect(machine: PreviewFixtures.machineID)
    }
}
