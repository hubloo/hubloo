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
        let model = ChatModel(sessionID: "ses_1", store: store, commands: NoCommands())

        await model.load()
        #expect(model.loadFailed, "the service did not answer the items")

        transport.on("GET", "/v1/sessions/ses_1/items", answer: Hubloo_V1_ListItemsResponse())
        await model.load()
        #expect(!model.loadFailed)
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    /// The app opens on the chat of a session its cache holds before it reaches the service of the
    /// machine, which restarts as a new version of the app installs it: the chat loads once the
    /// app reaches it, and never says it could not.
    @Test func aChatOpenedBeforeItsMachineIsReachedLoadsOnceItIs() async {
        let transport = FakeTransport()
        let session = PreviewFixtures.session("ses_early", "Auth", cwd: "/repo", state: .waiting)
        transport.on(
            "GET", "/v1/sessions/ses_early/items",
            answer: Hubloo_V1_ListItemsResponse.with {
                $0.items = [
                    .with {
                        $0.id = "itm_early"
                        $0.sessionID = "ses_early"
                        $0.position = 1
                    }
                ]
            })
        let store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: [session])]))
        let model = ChatModel(sessionID: "ses_early", store: store, commands: NoCommands())

        let loading = Task { await model.load() }
        await Task.yield()
        #expect(!model.loadFailed, "the chat waits for the machine")
        await store.connect(
            machine: PreviewFixtures.machineID, client: ServiceClient(transport: transport),
            transport: OfflineStreamTransport())
        await loading.value

        #expect(!model.loadFailed)
        #expect(store.items(for: "ses_early", scope: .main)?.map(\.id) == ["itm_early"])
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    /// A chat whose machine the app never reaches stops trying once its tries are spent, and says
    /// it could not load.
    @Test func aChatWhoseMachineIsNeverReachedSaysSoOnceItsTriesAreSpent() async {
        let session = PreviewFixtures.session("ses_never", "Auth", cwd: "/repo", state: .waiting)
        let store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: [session])]))
        let model = ChatModel(sessionID: "ses_never", store: store, commands: NoCommands())
        model.machineRetry = (tries: 3, delay: .milliseconds(1))

        await model.load()

        #expect(model.loadFailed)
        #expect(store.items(for: "ses_never", scope: .main) == nil)
    }

    @Test func anArchivedSessionTheStoreDoesNotHoldIsReadAsItOpens() async {
        let transport = FakeTransport()
        var archived = PreviewFixtures.session("ses_old", "Import", cwd: "/repo", state: .done)
        archived.archived = true
        transport.on("GET", "/v1/sessions/ses_old", answer: Hubloo_V1_GetSessionResponse.with { $0.session = archived })
        transport.on("GET", "/v1/sessions/ses_old/items", answer: Hubloo_V1_ListItemsResponse())
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport)
        let model = ChatModel(sessionID: "ses_old", store: store, commands: NoCommands())

        await model.load()

        #expect(!model.loadFailed)
        #expect(store.session("ses_old")?.archived == true)
        #expect(model.title == "Import")
        await store.disconnect(machine: PreviewFixtures.machineID)
    }
}
