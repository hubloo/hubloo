import Foundation
import Testing

@testable import Kit

/// The one copy of an asset in clear, which Quick Look and a player read: where it is written, who
/// may read it, what it is named, and every moment it is erased.
@Suite struct AssetStoreFileTests {
    private let transport = FakeHTTPTransport()
    private let directory = FileManager.default.temporaryDirectory.appending(
        path: "kit-asset-files-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var client: ServiceClient { ServiceClient(transport: transport) }

    private func store() -> AssetStore {
        AssetStore(directory: directory, keys: InMemoryCacheKeyStore())
    }

    private func answer(_ assetID: String, with data: Data) {
        transport.on("GET", "/v1/sessions/s/assets/\(assetID)") { _ in
            HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: data)
        }
    }

    private func file(
        _ assets: AssetStore, machineID: String = "m1", sessionID: String = "s", assetID: String = "ast_1",
        name: String = "settings.png"
    ) async throws -> URL {
        try await assets.openableFile(
            of: Self.asset(assetID, name: name), machineID: machineID, client: client, sessionID: sessionID)
    }

    /// An image asset of a card.
    private static func asset(_ assetID: String, name: String) -> Hubloo_V1_CardAsset {
        .with {
            $0.assetID = assetID
            $0.name = name
            $0.mediaType = "image/png"
        }
    }

    private func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    private func permissions(_ url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func aClearCopyIsWrittenOnceForTheUserAloneUnderTheNameOfItsSource() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("ast_1", with: Data("a screenshot".utf8))
        let assets = store()

        let first = try await file(assets)
        let again = try await file(assets)

        #expect(first == again)
        #expect(transport.requests.count == 1, "the copy is written once, from the asset kept")
        #expect(first.lastPathComponent == "settings.png", "Quick Look shows the name of the source")
        #expect(try Data(contentsOf: first) == Data("a screenshot".utf8))
        #expect(try permissions(first) == 0o600)
        let root = directory.path(percentEncoded: false)
        var folder = first.deletingLastPathComponent()
        while folder.path(percentEncoded: false).count > root.count {
            #expect(try permissions(folder) == 0o700, "\(folder.lastPathComponent)")
            folder = folder.deletingLastPathComponent()
        }
        let open = directory.appending(path: "open", directoryHint: .isDirectory).path(percentEncoded: false)
        let path = first.path(percentEncoded: false)
        #expect(path.hasPrefix(open))
        #expect(!path.contains("ast_1") && !path.dropFirst(root.count).contains("m1"), "no identifier in a name")
    }

    @Test func aClearCopyNeverOpensAsAnythingButItsMediaType() {
        #expect(AssetStore.fileName("settings.png", mediaType: "image/png") == "settings.png")
        #expect(AssetStore.fileName("photo.jpg", mediaType: "image/jpeg") == "photo.jpg")
        #expect(AssetStore.fileName("run.command", mediaType: "image/png") == "run.command.png")
        #expect(AssetStore.fileName("../../etc/passwd", mediaType: "image/png") == "_.._etc_passwd.png")
        #expect(AssetStore.fileName(".hidden.png", mediaType: "image/png") == "hidden.png")
        #expect(AssetStore.fileName("", mediaType: "application/pdf") == "asset.pdf")
        #expect(AssetStore.fileName("notes", mediaType: "") == "notes.bin")
        let long = String(repeating: "a", count: 300) + ".png"
        #expect(AssetStore.fileName(long, mediaType: "image/png").count == AssetStore.longestName + ".png".count)
    }

    @Test func theClearCopiesOfASessionGoAsItsChatCloses() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("ast_1", with: Data([1]))
        transport.on("GET", "/v1/sessions/t/assets/ast_1") { _ in HTTPResponse(status: 200, body: Data([2])) }
        let assets = store()
        let closed = try await file(assets)
        let other = try await file(assets, sessionID: "t")

        await assets.eraseOpenableFiles(machineID: "m1", sessionID: "s")

        #expect(!exists(closed))
        #expect(exists(other), "the chat of another session keeps its copies")
        let remade = try await file(assets)
        #expect(exists(remade), "a copy asked again is written again")
        #expect(transport.requests.count == 2, "from the asset kept sealed")
    }

    @Test func theClearCopiesGoWithTheAssetsOfTheirMachineAndWithAWipe() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("ast_1", with: Data([1]))
        let assets = store()
        let forgotten = try await file(assets)
        let kept = try await file(assets, machineID: "m2")

        await assets.forget(machineID: "m1")
        #expect(!exists(forgotten) && exists(kept))

        await assets.wipe()
        #expect(!exists(kept))
    }

    @Test func theClearCopiesGoAsTheAppQuitsAndWhatALaunchLeftGoesAsTheNextStarts() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        answer("ast_1", with: Data([1]))
        let quitting = store()
        let erased = try await file(quitting)
        quitting.eraseOpenableFiles()
        #expect(!exists(erased))

        let crashed = try await file(store())
        let next = store()
        next.sweepOpenableFiles()
        #expect(!exists(crashed), "a launch that crashed left its copies to the next")
        #expect(exists(try await file(next)))
    }

    @Test func aCopyWhoseFetchWasUnderWayAsTheCopiesWereErasedIsNotWritten() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = GatedAssetTransport(body: Data([6]))
        let assets = store()
        let written = Task {
            try await assets.openableFile(
                of: Self.asset("ast_1", name: "settings.png"), machineID: "m1",
                client: ServiceClient(transport: gate), sessionID: "s")
        }
        await gate.requested()

        await assets.eraseOpenableFiles(machineID: "m1", sessionID: "s")
        gate.answer()

        await #expect(throws: CancellationError.self) { try await written.value }
        let open = directory.appending(path: "open", directoryHint: .isDirectory)
        let left = FileManager.default.enumerator(atPath: open.path(percentEncoded: false))?.allObjects ?? []
        #expect(!left.contains { ($0 as? String)?.hasSuffix(".png") == true })
    }
}

/// GatedAssetTransport answers every request with body once told to, so a test acts while a request
/// is under way.
private final class GatedAssetTransport: Transport {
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
