import Foundation
import Testing

@testable import Kit

private func moduleEvent(
    _ seq: Int64, _ moduleID: String, version: Int64, order: Int32 = 0, title: String? = "Git"
) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.module = .with {
                $0.moduleID = moduleID
                $0.sessionID = "ses_1"
                $0.version = version
                $0.order = order
                if let title { $0.view = .with { $0.section = .with { $0.title = title } } }
            }
        })
}

extension StoreTests {
    @Test func showsTheModulesOfASessionInTheirOrder() async {
        let store = await storeWithSession()

        store.apply(moduleEvent(2, "ci", version: 1, order: 2, title: "CI"), from: "m1")
        store.apply(moduleEvent(3, "git", version: 1, order: 1), from: "m1")

        #expect(store.modules(for: "ses_1").map(\.moduleID) == ["git", "ci"])
        #expect(store.modules(for: "ses_1").first?.view.section.title == "Git")
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheNewestStateOfAModule() async {
        let store = await storeWithSession()

        store.apply(moduleEvent(2, "git", version: 3, title: "new"), from: "m1")
        store.apply(moduleEvent(3, "git", version: 2, title: "old"), from: "m1")

        #expect(store.modules(for: "ses_1").map(\.view.section.title) == ["new"])
        await store.disconnect(machine: "m1")
    }

    @Test func hidesAModuleWithNothingToShow() async {
        let store = await storeWithSession()
        store.apply(moduleEvent(2, "git", version: 1), from: "m1")

        store.apply(moduleEvent(3, "git", version: 2, title: nil), from: "m1")
        store.apply(moduleEvent(4, "git", version: 1), from: "m1")

        #expect(store.modules(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func savesAndRestoresTheModules() async {
        let store = await storeWithSession()
        store.apply(moduleEvent(2, "git", version: 4), from: "m1")

        let restored = Store(snapshot: store.snapshot())

        #expect(restored.modules(for: "ses_1").map(\.version) == [4])
        store.apply(sessionEvent(3, session("ses_1", archived: true)), from: "m1")
        store.apply(.reload(sessions: [], cursor: 9), from: "m1")
        #expect(store.modules(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func runsAModuleActionOnTheMachineOfItsSession() async throws {
        let other = FakeHTTPTransport()
        let store = await storeWithSession()
        await store.connect(machine: "m2", client: ServiceClient(transport: other), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_2")), from: "m2")
        other.on("POST", "/v1/sessions/ses_2/modules/git/actions/push", answer: Hubloo_V1_RunModuleActionResponse())

        try await store.runModuleAction(sessionID: "ses_2", moduleID: "git", actionID: "push")

        #expect(other.requests.map(\.path) == ["/v1/sessions/ses_2/modules/git/actions/push"])
        #expect(http.requests.isEmpty)
        await #expect(throws: StoreError.unknownSession("ses_9")) {
            try await store.runModuleAction(sessionID: "ses_9", moduleID: "git", actionID: "push")
        }
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }
}
