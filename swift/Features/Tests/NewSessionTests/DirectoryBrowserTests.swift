import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import NewSession

/// Disk is the disk of a machine as its service lists it: the home, then the directories by path. A
/// path it does not hold is answered as the service answers it.
@MainActor
private final class Disk {
    var directories: [String: [String]] = [
        "/Users/alanturing": ["Documents", "dev"],
        "/Users/alanturing/dev": ["api", "hubloo"],
        "/Users": ["alanturing"],
        "/": ["Users", "srv"],
    ]
    var errors: [String: Int] = [:]
    private(set) var asked: [String] = []

    func list(_ path: String) throws -> Hubloo_V1_ListDirectoriesResponse {
        asked.append(path)
        let listed = path.isEmpty ? "/Users/alanturing" : path
        if let status = errors[listed] { throw APIError(status: status, code: "", message: "") }
        guard let names = directories[listed] else { throw APIError(status: 404, code: "NOT_FOUND", message: "") }
        return .with {
            $0.path = listed
            $0.directories = names.map { name in
                .with {
                    $0.name = name
                    $0.path = (listed == "/" ? "" : listed) + "/" + name
                }
            }
        }
    }
}

/// directory is the directory at path.
private func directory(_ path: String) -> Hubloo_V1_Directory {
    .with {
        $0.path = path
        $0.name = (path as NSString).lastPathComponent
    }
}

@MainActor @Suite struct DirectoryBrowserTests {
    private func browser(_ disk: Disk) -> DirectoryBrowserModel {
        DirectoryBrowserModel { try disk.list($0) }
    }

    @Test func startsAtTheHomeOfTheService() async {
        let disk = Disk()
        let model = browser(disk)

        await model.start()
        await model.start()

        #expect(disk.asked == [""], "the home is asked for once, by an empty path")
        #expect(model.path == "/Users/alanturing")
        #expect(model.home == "/Users/alanturing")
        #expect(model.name == "alanturing")
        #expect(model.directories.map(\.name) == ["Documents", "dev"])
        #expect(!model.isLoading)
        #expect(model.failure == nil)
    }

    @Test func goesIntoADirectoryAndBackUp() async throws {
        let disk = Disk()
        let model = browser(disk)
        await model.start()

        await model.open(try #require(model.directories.last))
        #expect(model.path == "/Users/alanturing/dev")
        #expect(model.directories.map(\.path) == ["/Users/alanturing/dev/api", "/Users/alanturing/dev/hubloo"])
        #expect(model.parent == "/Users/alanturing")

        await model.up()
        await model.up()
        #expect(model.path == "/Users")
        #expect(model.parent == "/")
        await model.up()
        #expect(model.path == "/")
        #expect(model.name == "/")
        #expect(model.parent == nil, "nothing holds the root")
        await model.up()
        #expect(disk.asked == ["", "/Users/alanturing/dev", "/Users/alanturing", "/Users", "/"])
        #expect(model.home == "/Users/alanturing", "the home stays the one the service named")
    }

    @Test(arguments: [
        (400, DirectoryFailure.notADirectory("dev")), (404, .missing("dev")), (403, .unreadable("dev")),
        (500, .unreachable), (401, .unreachable),
    ])
    func saysWhyADirectoryWasNotListed(status: Int, failure: DirectoryFailure) async throws {
        let disk = Disk()
        disk.errors["/Users/alanturing/dev"] = status
        let model = browser(disk)
        await model.start()

        await model.open(try #require(model.directories.last))

        #expect(model.failure == failure, "it names the directory asked for")
        #expect(failure.canRetry == (failure == .unreachable), "what the machine refused it refuses again")
        if case .unreadable = failure { #expect(failure.text.contains("“dev”")) }
        #expect(model.path == "/Users/alanturing", "the directory shown stays")
        #expect(model.directories.map(\.name) == ["Documents", "dev"])
        #expect(!model.isLoading)
    }

    @Test func aMachineThatDoesNotAnswerIsTold() {
        #expect(DirectoryFailure(URLError(.timedOut), name: "dev") == .unreachable)
        #expect(DirectoryFailure(RemoteMachineError.serverKeyMismatch, name: "dev") == .unreachable)
        #expect(!DirectoryFailure.unreachable.text.isEmpty)
    }

    @Test func retriesWhatFailed() async throws {
        let disk = Disk()
        disk.errors["/Users/alanturing/dev"] = 500
        let model = browser(disk)
        await model.start()
        await model.open(try #require(model.directories.last))

        disk.errors = [:]
        await model.retry()

        #expect(model.failure == nil)
        #expect(model.path == "/Users/alanturing/dev")
        #expect(disk.asked.suffix(2) == ["/Users/alanturing/dev", "/Users/alanturing/dev"])
    }

    @Test func retriesTheHomeWhenTheMachineDidNotAnswerAtFirst() async {
        let disk = Disk()
        disk.errors["/Users/alanturing"] = 500
        let model = browser(disk)
        await model.start()
        #expect(model.failure == .unreachable)
        #expect(model.path == nil)

        disk.errors = [:]
        await model.retry()

        #expect(model.path == "/Users/alanturing")
        #expect(model.home == "/Users/alanturing")
        #expect(disk.asked == ["", ""])
    }

    @Test func cancelsTheListingANewOneReplaces() async {
        let cancelled = Mutex(false)
        let model = DirectoryBrowserModel { path in
            if path == "/slow" {
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch {
                    cancelled.withLock { $0 = true }
                    throw error
                }
            }
            return .with { $0.path = path }
        }

        let slow = Task { await model.open(directory("/slow")) }
        await eventually("the slow listing to start") { model.isLoading }
        await model.open(directory("/fast"))
        await slow.value

        #expect(cancelled.withLock { $0 }, "the listing replaced is cancelled")
        #expect(model.path == "/fast")
        #expect(model.failure == nil)
        #expect(!model.isLoading)
    }

    @Test func cancelsTheListingUnderWayAsTheBrowserLeaves() async {
        let model = DirectoryBrowserModel { _ in
            try await Task.sleep(for: .seconds(3600))
            return Hubloo_V1_ListDirectoriesResponse()
        }

        let listing = Task { await model.start() }
        await eventually("the listing to start") { model.isLoading }
        model.cancel()
        await listing.value

        #expect(model.failure == nil, "a listing given up fails nowhere")
        #expect(!model.isLoading)
        #expect(model.path == nil)
    }

    @Test func aListingGivenUpFailsNowhere() async {
        let model = DirectoryBrowserModel { _ in throw CancellationError() }

        await model.start()

        #expect(model.failure == nil)
        #expect(!model.isLoading)
    }

    @Test func listsTheDirectoriesOfTheMachineThroughItsService() async throws {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/directories",
            answer: Hubloo_V1_ListDirectoriesResponse.with {
                $0.path = "/Users/alanturing/My Projects"
                $0.directories = [.with { $0.name = "api" }]
            })
        let store = await Store.connected(machine: "turing", transport: transport)
        let model = DirectoryBrowserModel { try await store.directories(on: "turing", in: $0) }

        await model.open(directory("/Users/alanturing/My Projects"))

        #expect(model.directories.map(\.name) == ["api"])
        #expect(transport.requests.last?.path == "/v1/directories?path=/Users/alanturing/My%20Projects")
        await store.disconnect(machine: "turing")
    }
}
