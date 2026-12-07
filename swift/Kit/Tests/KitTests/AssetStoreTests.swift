import Foundation
import Testing

@testable import Kit

@Suite struct AssetStoreTests {
    private let transport = FakeHTTPTransport()
    private let directory = FileManager.default.temporaryDirectory.appending(
        path: "kit-assets-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func store() -> AssetStore {
        AssetStore(client: ServiceClient(transport: transport), directory: directory)
    }

    private func answer(_ path: String, with data: Data) {
        transport.on("GET", path) { _ in HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: data) }
    }

    @Test func assetStoreFetchesOnceThenReadsTheDisk() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/ast_1", with: Data([1, 2, 3]))
        let assets = store()

        let first = try await assets.data(sessionID: "s", assetID: "ast_1")
        let second = try await assets.data(sessionID: "s", assetID: "ast_1")
        let afterRelaunch = try await store().data(sessionID: "s", assetID: "ast_1")

        #expect([first, second, afterRelaunch] == Array(repeating: Data([1, 2, 3]), count: 3))
        #expect(transport.requests.count == 1, "an asset never changes: it is fetched once")
        #expect(FileManager.default.contents(atPath: directory.appending(path: "ast_1").path()) == Data([1, 2, 3]))
    }

    @Test func assetStoreKeepsNothingOfAFailedFetch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = store()

        await #expect(throws: APIError.self) { try await assets.data(sessionID: "s", assetID: "ast_1") }
        answer("/v1/sessions/s/assets/ast_1", with: Data([4]))
        let data = try await assets.data(sessionID: "s", assetID: "ast_1")

        #expect(data == Data([4]))
        #expect(transport.requests.count == 2)
    }

    @Test func assetStoreKeepsEveryAssetInsideItsDirectory() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/..%2Fescape", with: Data([5]))

        let data = try await store().data(sessionID: "s", assetID: "../escape")

        #expect(data == Data([5]))
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path())
        #expect(kept.count == 1)
        #expect(kept.allSatisfy { !$0.contains("/") && $0 != ".." })
        let outside = directory.deletingLastPathComponent().appending(path: "escape")
        #expect(!FileManager.default.fileExists(atPath: outside.path()))
    }

    @Test func assetStoreLivesInTheCachesOfTheApp() throws {
        let caches = URL(filePath: "/caches", directoryHint: .isDirectory)

        #expect(
            AssetStore.directory(in: caches, bundleIdentifier: "com.example").path(percentEncoded: false)
                == "/caches/com.example/card-assets/")
        #expect(
            AssetStore.directory(in: caches, bundleIdentifier: nil).path(percentEncoded: false)
                == "/caches/com.hubloo.app/card-assets/")
    }
}
