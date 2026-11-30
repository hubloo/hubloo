import Foundation
import Testing

@testable import Kit

/// A folder of its own under the temporary directory, deleted by remove().
private struct TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "kit-cache-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var databasePath: String { url.appending(path: "Cache.sqlite").path(percentEncoded: false) }

    /// The bytes of the database and of its write-ahead log.
    func databaseBytes() throws -> Data {
        var bytes = Data()
        for suffix in ["", "-wal"] {
            if let data = FileManager.default.contents(atPath: databasePath + suffix) { bytes.append(data) }
        }
        return bytes
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

private let planted = "PLANTED-7f3a9c"

private let oneMachine = CacheBatch(machines: [
    "m1": .init(
        replaces: true, identity: "mch_1", cursor: 5,
        sessions: [
            .with {
                $0.id = "ses_1"
                $0.title = "title \(planted)"
            }
        ],
        itemPages: [
            "ses_1": .init(items: [
                .with {
                    $0.id = "itm_1"
                    $0.sessionID = "ses_1"
                    $0.position = 1
                    $0.agentText = .with { $0.text = "text \(planted)" }
                }
            ])
        ],
        modules: [
            "ses_1": [
                .with {
                    $0.moduleID = "git"
                    $0.sessionID = "ses_1"
                    $0.view = .with { $0.section = .with { $0.title = "module \(planted)" } }
                }
            ]
        ],
        gitStates: [
            "ses_1": .with {
                $0.sessionID = "ses_1"
                $0.branch = "branch \(planted)"
            }
        ],
        projects: [
            .with {
                $0.id = "prj_1"
                $0.name = "project \(planted)"
                $0.remote = "github.com/hubloo/\(planted)"
            }
        ])
])

@Suite struct SQLiteCacheTests {
    private let keys = InMemoryCacheKeyStore()

    @Test func passesTheContractInMemory() async throws {
        try await CacheContract { [keys] in try await SQLiteCache(keys: keys) }.run()
    }

    @Test func passesTheContractInAFile() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        var count = 0
        try await CacheContract { [keys] in
            count += 1
            return try await SQLiteCache(
                path: folder.url.appending(path: "\(count).sqlite").path(percentEncoded: false), keys: keys)
        }.run()
    }

    @Test func keepsWhatItHoldsWhenOpenedAgain() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await SQLiteCache(path: folder.databasePath, keys: keys).write(oneMachine)

        let reopened = try await SQLiteCache(path: folder.databasePath, keys: keys)
        let machine = try #require(await reopened.load().machines["m1"])

        #expect(machine.cursor == 5)
        #expect(machine.sessions.first?.title == "title \(planted)")
        #expect(machine.items["ses_1"]?.first?.agentText.text == "text \(planted)")
        #expect(machine.modules["ses_1"]?.first?.view.section.title == "module \(planted)")
        #expect(machine.gitStates["ses_1"]?.branch == "branch \(planted)")
        #expect(machine.projects.first?.name == "project \(planted)")
    }

    @Test func neverWritesTheContentOfTheUserInClear() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let cache = try await SQLiteCache(path: folder.databasePath, keys: keys)

        try await cache.write(oneMachine)

        let bytes = try folder.databaseBytes()
        #expect(bytes.range(of: Data("ses_1".utf8)) != nil)
        #expect(bytes.range(of: Data("prj_1".utf8)) != nil)
        #expect(bytes.range(of: Data(planted.utf8)) == nil)
    }

    @Test func erasesWhatALostKeySealed() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await SQLiteCache(path: folder.databasePath, keys: keys).write(oneMachine)
        keys.forget()

        let cache = try await SQLiteCache(path: folder.databasePath, keys: keys)

        #expect(await cache.load().machines.isEmpty)
        try await cache.write(oneMachine)
        #expect(try await SQLiteCache(path: folder.databasePath, keys: keys).load().machines["m1"]?.cursor == 5)
    }

    @Test func erasesARecordThatDoesNotDecrypt() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await SQLiteCache(path: folder.databasePath, keys: keys).write(oneMachine)
        try SQLiteDatabase(path: folder.databasePath).execute(
            "UPDATE item SET data = x'00112233445566778899aabbccddeeff00112233445566778899'")

        let cache = try await SQLiteCache(path: folder.databasePath, keys: keys)

        #expect(await cache.load().machines.isEmpty)
        #expect(await cache.load().machines.isEmpty)
    }

    @Test(arguments: [
        "UPDATE session SET data = (SELECT data FROM session WHERE id = 'ses_1') WHERE id = 'ses_2'",
        "UPDATE session SET data = (SELECT data FROM session WHERE machine_id = 'm1' AND id = 'ses_1') WHERE machine_id = 'm2'",
        "UPDATE item SET position = 9",
        "UPDATE git_state SET data = (SELECT data FROM git_state WHERE session_id = 'ses_1') WHERE session_id = 'ses_2'",
        "UPDATE project SET id = 'prj_2'",
    ])
    func refusesARecordCopiedOntoAnotherRow(copy: String) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        var batch = oneMachine
        batch.machines["m1"]?.sessions.append(.with { $0.id = "ses_2" })
        batch.machines["m1"]?.gitStates["ses_2"] = .with { $0.sessionID = "ses_2" }
        batch.machines["m2"] = .init(replaces: true, sessions: [.with { $0.id = "ses_1" }])
        try await SQLiteCache(path: folder.databasePath, keys: keys).write(batch)
        try SQLiteDatabase(path: folder.databasePath).execute(copy)

        let cache = try await SQLiteCache(path: folder.databasePath, keys: keys)

        #expect(await cache.load().machines.isEmpty)
    }

    @Test func boundsEachRecordToTheIdentifiersOfItsRow() {
        #expect(CacheSeal.authenticated(["ab", "c"]) != CacheSeal.authenticated(["a", "bc"]))
        #expect(
            CacheSeal.authenticated(["item", "m1"]) == Data([0, 0, 0, 4]) + Data("item".utf8) + Data([0, 0, 0, 2])
                + Data("m1".utf8))
    }

    @Test func erasesASchemaOfAnotherVersion() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await SQLiteCache(path: folder.databasePath, keys: keys).write(oneMachine)
        try SQLiteDatabase(path: folder.databasePath).execute("PRAGMA user_version = 99")

        let cache = try await SQLiteCache(path: folder.databasePath, keys: keys)

        #expect(await cache.load().machines.isEmpty)
        try await cache.write(oneMachine)
        #expect(await cache.load().machines["m1"]?.cursor == 5)
        #expect(try SQLiteDatabase(path: folder.databasePath).userVersion() == SQLiteCache.schemaVersion)
    }

    @Test func rebuildsAFileThatIsNotADatabase() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try Data(repeating: 7, count: 4096).write(to: URL(filePath: folder.databasePath))

        let cache = try await SQLiteCache(path: folder.databasePath, keys: keys)

        #expect(await cache.load().machines.isEmpty)
        try await cache.write(oneMachine)
        #expect(await cache.load().machines["m1"]?.cursor == 5)
    }

    @Test func livesInAFolderOfTheAppUnderCaches() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }

        let location = try SQLiteCache.location(in: folder.url, bundleIdentifier: "com.hubloo.test")

        #expect(location.lastPathComponent == "Cache.sqlite")
        #expect(location.deletingLastPathComponent().lastPathComponent == "com.hubloo.test")
        #expect(
            FileManager.default.fileExists(atPath: location.deletingLastPathComponent().path(percentEncoded: false)))
    }
}
