import Foundation
import Testing

@testable import Kit

/// GatedTransport answers every request with body once told to, so a test acts while a request is
/// under way.
private final class GatedTransport: Transport {
    private let body: Data
    private let started = AsyncStream<Void>.makeStream()
    private let gate = AsyncStream<Void>.makeStream()

    init(body: Data) {
        self.body = body
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        started.continuation.yield()
        for await _ in gate.stream { break }
        return HTTPResponse(status: 200, body: body)
    }

    /// Returns once a request is under way.
    func requested() async {
        for await _ in started.stream { return }
    }

    /// Lets the request under way answer.
    func answer() {
        gate.continuation.yield()
    }
}

@Suite struct AssetStoreTests {
    private let transport = FakeHTTPTransport()
    private let other = FakeHTTPTransport()
    private let keys = InMemoryCacheKeyStore()
    private let directory = FileManager.default.temporaryDirectory.appending(
        path: "kit-assets-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var client: ServiceClient { ServiceClient(transport: transport) }

    private func store(keys: any CacheKeyStore) -> AssetStore {
        AssetStore(directory: directory, keys: keys)
    }

    private func answer(_ path: String, with data: Data, on transport: FakeHTTPTransport? = nil) {
        (transport ?? self.transport).on("GET", path) { _ in
            HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: data)
        }
    }

    /// The files kept under the folder of the assets, by their path under it.
    private func files() -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: directory.path()) else { return [] }
        var files: [String] = []
        while let path = enumerator.nextObject() as? String {
            if enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular { files.append(path) }
        }
        return files.sorted()
    }

    @Test func assetStoreFetchesOnceThenReadsTheDisk() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/ast_1", with: Data([1, 2, 3]))
        let assets = store(keys: keys)

        let first = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        let second = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        let afterRelaunch = try await store(keys: keys).data(
            machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")

        #expect([first, second, afterRelaunch] == Array(repeating: Data([1, 2, 3]), count: 3))
        #expect(transport.requests.count == 1, "an asset never changes: it is fetched once")
        #expect(files().count == 1)
    }

    @Test func assetStoreSealsWhatItKeeps() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = Data("a screenshot of the project".utf8)
        answer("/v1/sessions/s/assets/ast_1", with: plain)

        _ = try await store(keys: keys).data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")

        let file = directory.appending(path: try #require(files().first))
        let kept = try Data(contentsOf: file)
        #expect(kept != plain)
        #expect(kept.firstRange(of: plain) == nil, "never in clear")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path())
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(!files().contains { $0.contains("ast_1") || $0.contains("m1") }, "no identifier in a name")
    }

    @Test func assetStoreKeepsTheAssetsOfEachMachineApart() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/ast_1", with: Data([1]))
        answer("/v1/sessions/s/assets/ast_1", with: Data([2]), on: other)
        let assets = store(keys: keys)

        let first = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        let second = try await assets.data(
            machineID: "m2", client: ServiceClient(transport: other), sessionID: "s", assetID: "ast_1")
        let firstAgain = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")

        #expect([first, second, firstAgain] == [Data([1]), Data([2]), Data([1])])
        #expect(transport.requests.count == 1 && other.requests.count == 1)
        #expect(files().count == 2)
        #expect(Set(files().map { $0.split(separator: "/").first }).count == 2, "a folder per machine")
    }

    @Test func assetStoreFetchesAgainAFileThatDoesNotOpen() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/ast_1", with: Data([1, 2, 3]))
        _ = try await store(keys: keys).data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        let file = directory.appending(path: try #require(files().first))
        try Data("damaged".utf8).write(to: file)

        let mended = try await store(keys: keys).data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        let underANewKey = try await store(keys: InMemoryCacheKeyStore()).data(
            machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")

        #expect(mended == Data([1, 2, 3]) && underANewKey == Data([1, 2, 3]))
        #expect(transport.requests.count == 3, "a file that does not open is fetched again")
        #expect(files().count == 1)
    }

    @Test func assetStoreForgetsTheAssetsOfAMachine() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/ast_1", with: Data([1]))
        answer("/v1/sessions/s/assets/ast_2", with: Data([2]), on: other)
        let assets = store(keys: keys)
        _ = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        _ = try await assets.data(
            machineID: "m2", client: ServiceClient(transport: other), sessionID: "s", assetID: "ast_2")
        let kept = files()

        await assets.forget(machineID: "m1")

        #expect(kept.count == 2)
        #expect(files().count == 1)
        _ = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        #expect(transport.requests.count == 2, "a forgotten asset is fetched again")
    }

    @Test func assetStoreKeepsNothingOfAFetchUnderWayAsTheAssetsAreWiped() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = GatedTransport(body: Data([6]))
        let assets = store(keys: keys)
        async let fetched = assets.data(
            machineID: "m1", client: ServiceClient(transport: gate), sessionID: "s", assetID: "ast_1")
        await gate.requested()

        await assets.wipe()
        gate.answer()

        #expect(try await fetched == Data([6]), "the fetch under way still gives its bytes")
        #expect(files().isEmpty, "but keeps nothing the wipe would have erased")
        answer("/v1/sessions/s/assets/ast_1", with: Data([6]))
        _ = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        #expect(files().count == 1, "a fetch after the wipe keeps its asset")
    }

    @Test func assetStoreKeepsNothingOfAFailedFetch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = store(keys: keys)

        await #expect(throws: APIError.self) {
            try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")
        }
        #expect(files().isEmpty)
        answer("/v1/sessions/s/assets/ast_1", with: Data([4]))
        let data = try await assets.data(machineID: "m1", client: client, sessionID: "s", assetID: "ast_1")

        #expect(data == Data([4]))
        #expect(transport.requests.count == 2)
    }

    @Test func assetStoreKeepsEveryAssetInsideItsDirectory() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("/v1/sessions/s/assets/..%2F..%2Fescape", with: Data([5]))

        let data = try await store(keys: keys).data(
            machineID: "../m", client: client, sessionID: "s", assetID: "../../escape")

        #expect(data == Data([5]))
        #expect(files().count == 1)
        #expect(files().allSatisfy { !$0.contains("..") })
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
