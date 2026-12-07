import Foundation
import Testing

@testable import Kit

extension StoreTests {
    @Test func readsTheAssetsOfASessionFromItsMachineAndForgetsThemWithIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "kit-store-assets-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(
            sleep: sleeper.sleep, makeID: { "msg_1" },
            assets: AssetStore(directory: directory, keys: InMemoryCacheKeyStore()))
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        http.on("GET", "/v1/sessions/ses_1/assets/ast_1") { _ in HTTPResponse(status: 200, body: Data([7])) }
        let held = { (FileManager.default.enumerator(atPath: directory.path())?.allObjects ?? []).count }

        let first = try await store.asset("ses_1", assetID: "ast_1")
        let second = try await store.asset("ses_1", assetID: "ast_1")

        #expect(first == Data([7]) && second == Data([7]))
        #expect(http.requests.count == 1, "kept once fetched")
        #expect(held() > 0)
        await #expect(throws: StoreError.unknownSession("ses_9")) { try await store.asset("ses_9", assetID: "ast_1") }
        await store.disconnect(machine: "m1")
        await eventually("the assets of the machine forgotten") { held() == 0 }
    }

    @Test func anotherServiceOnTheMachineForgetsItsAssets() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "kit-store-assets-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(
            sleep: sleeper.sleep, makeID: { "msg_1" },
            assets: AssetStore(directory: directory, keys: InMemoryCacheKeyStore()))
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(.hello(.with { $0.machine = .with { $0.id = "mch_1" } }), from: "m1")
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        http.on("GET", "/v1/sessions/ses_1/assets/ast_1") { _ in HTTPResponse(status: 200, body: Data([7])) }
        let held = { (FileManager.default.enumerator(atPath: directory.path())?.allObjects ?? []).count }
        _ = try await store.asset("ses_1", assetID: "ast_1")
        #expect(held() > 0)

        store.apply(.hello(.with { $0.machine = .with { $0.id = "mch_2" } }), from: "m1")

        await eventually("the assets of the former service forgotten") { held() == 0 }
        await store.disconnect(machine: "m1")
    }

    @Test func wipingTheCacheErasesTheAssets() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "kit-store-assets-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(
            sleep: sleeper.sleep, makeID: { "msg_1" },
            assets: AssetStore(directory: directory, keys: InMemoryCacheKeyStore()))
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        http.on("GET", "/v1/sessions/ses_1/assets/ast_1") { _ in HTTPResponse(status: 200, body: Data([7])) }
        let held = { (FileManager.default.enumerator(atPath: directory.path())?.allObjects ?? []).count }
        _ = try await store.asset("ses_1", assetID: "ast_1")
        #expect(held() > 0)

        await store.wipeCache()

        #expect(held() == 0)
        _ = try await store.asset("ses_1", assetID: "ast_1")
        #expect(http.requests.count == 2, "fetched again once wiped")
        await store.disconnect(machine: "m1")
    }

    @Test func aStoreWithoutAssetsFetchesEachTime() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/assets/ast_1") { _ in HTTPResponse(status: 200, body: Data([7])) }

        _ = try await store.asset("ses_1", assetID: "ast_1")
        let data = try await store.asset("ses_1", assetID: "ast_1")

        #expect(data == Data([7]))
        #expect(http.requests.count == 2)
        await store.disconnect(machine: "m1")
    }
}
