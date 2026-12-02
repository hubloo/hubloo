import CryptoKit
import Foundation
import SwiftProtobuf

/// A SQLiteCache keeps the cache in a file of the system SQLite. The sessions, the items, the module
/// states, the git states and the projects are stored as their protobuf encoding sealed with
/// AES-GCM under the key of a
/// CacheKeyStore: titles and texts are the user's, and never written in clear. Only what the
/// queries need stays readable: identifiers, positions, cursors, the identity of each service, and
/// the state of each page (held, its scope, older items left, last opened).
///
/// It runs on a serial queue of its own, never on the caller's actor. Whatever cannot be read, a
/// damaged file, a schema of another version, a record that does not decrypt or decode, is erased
/// rather than repaired: the services fill the cache again.
public actor SQLiteCache: Cache {
    /// The version of the schema, kept in the header of the file. A cache rebuilds faster than it
    /// migrates: any other version is dropped and the schema created again.
    static let schemaVersion: Int64 = 3

    private let queue = DispatchSerialQueue(label: "hubloo.cache")
    let database: SQLiteDatabase
    let seal: CacheSeal
    private let pageLimit: Int

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Opens the cache in the file at path, created when missing, sealed with the key of keys; it
    /// holds at most pageLimit pages of items. It runs off the caller's actor: the keychain and the
    /// schema may take a while.
    public init(path: String, keys: any CacheKeyStore, pageLimit: Int = 20) async throws {
        let seal = CacheSeal(key: try keys.key())
        do {
            database = try Self.open(path, seal: seal)
        } catch let error as SQLiteError where error.isDamagedFile {
            // A damaged file is deleted: the services fill it again. A busy one is left alone.
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
            database = try Self.open(path, seal: seal)
        }
        self.seal = seal
        self.pageLimit = pageLimit
    }

    /// Opens a cache held in memory, gone with it: for the tests and a scratch instance of the app.
    public init(keys: any CacheKeyStore, pageLimit: Int = 20) async throws {
        seal = CacheSeal(key: try keys.key())
        database = try Self.open(":memory:", seal: seal)
        self.pageLimit = pageLimit
    }

    public func load() -> StoreSnapshot {
        do {
            return try snapshot()
        } catch {
            try? wipe()
            return StoreSnapshot()
        }
    }

    public func write(_ batch: CacheBatch) throws {
        guard !batch.isEmpty else { return }
        try database.transaction {
            for machineID in batch.forgottenMachines {
                try database.execute("DELETE FROM machine WHERE id = ?", [.text(machineID)])
            }
            for (machineID, changes) in batch.machines {
                try apply(changes, of: machineID)
            }
            try dropPagesOverLimit()
        }
    }

    public func wipe() throws {
        try database.execute("DELETE FROM machine")
    }

    private func snapshot() throws -> StoreSnapshot {
        var snapshot = StoreSnapshot()
        try database.query("SELECT id, identity, cursor FROM machine") { row in
            snapshot.machines[row.text(0)] = StoreSnapshot.MachineSnapshot(
                cursor: row.integer(2), identity: row.text(1))
        }
        let sessions =
            "SELECT machine_id, id, data, items_cached, has_older_items, opened_at, items_scope FROM session"
        try database.query(sessions) { row in
            let machineID = row.text(0)
            let sessionID = row.text(1)
            let session = try seal.open(Hubloo_V1_Session.self, row.blob(2), ["session", machineID, sessionID])
            snapshot.machines[machineID]?.sessions.append(session)
            if row.integer(3) != 0 {
                snapshot.machines[machineID]?.items[sessionID] = []
                snapshot.machines[machineID]?.openedAt[sessionID] = Date(milliseconds: row.integer(5))
                let scope = ItemScope(cacheKey: row.text(6))
                if scope != .all { snapshot.machines[machineID]?.itemScopes[sessionID] = scope }
            }
            if row.integer(4) != 0 {
                snapshot.machines[machineID]?.sessionsWithOlderItems.insert(sessionID)
            }
        }
        let items =
            "SELECT machine_id, session_id, id, position, data FROM item ORDER BY machine_id, session_id, position"
        try database.query(items) { row in
            let (machineID, sessionID, itemID, position) = (row.text(0), row.text(1), row.text(2), row.integer(3))
            let item = try seal.open(
                Hubloo_V1_Item.self, row.blob(4), ["item", machineID, sessionID, itemID, String(position)])
            snapshot.machines[machineID]?.items[sessionID]?.append(item)
        }
        try database.query("SELECT machine_id, session_id, module_id, data FROM module") { row in
            let (machineID, sessionID, moduleID) = (row.text(0), row.text(1), row.text(2))
            let module = try seal.open(
                Hubloo_V1_ModuleState.self, row.blob(3), ["module", machineID, sessionID, moduleID])
            snapshot.machines[machineID]?.modules[sessionID, default: []].append(module)
        }
        try database.query("SELECT machine_id, session_id, data FROM git_state") { row in
            let (machineID, sessionID) = (row.text(0), row.text(1))
            let git = try seal.open(Hubloo_V1_GitState.self, row.blob(2), ["git", machineID, sessionID])
            snapshot.machines[machineID]?.gitStates[sessionID] = git
        }
        try database.query("SELECT machine_id, id, data FROM project") { row in
            let (machineID, projectID) = (row.text(0), row.text(1))
            let project = try seal.open(Hubloo_V1_Project.self, row.blob(2), ["project", machineID, projectID])
            snapshot.machines[machineID]?.projects.append(project)
        }
        return snapshot
    }

    private func apply(_ changes: CacheBatch.MachineChanges, of machineID: String) throws {
        if changes.replaces {
            try database.execute("DELETE FROM machine WHERE id = ?", [.text(machineID)])
            try database.execute("INSERT INTO machine (id, identity, cursor) VALUES (?, '', 0)", [.text(machineID)])
        }
        guard try database.exists("SELECT 1 FROM machine WHERE id = ?", [.text(machineID)]) else { return }
        if let identity = changes.identity {
            try database.execute("UPDATE machine SET identity = ? WHERE id = ?", [.text(identity), .text(machineID)])
        }
        if let cursor = changes.cursor {
            try database.execute("UPDATE machine SET cursor = ? WHERE id = ?", [.integer(cursor), .text(machineID)])
        }
        for sessionID in changes.removedSessions {
            try database.execute(
                "DELETE FROM session WHERE machine_id = ? AND id = ?", [.text(machineID), .text(sessionID)])
        }
        // An upsert, not a replace: replacing the row would delete the items of the session.
        let upsert = try database.prepare(
            """
            INSERT INTO session (machine_id, id, data) VALUES (?, ?, ?)
            ON CONFLICT (machine_id, id) DO UPDATE SET data = excluded.data
            """)
        for session in changes.sessions {
            let data = try seal.seal(session.cacheable, ["session", machineID, session.id])
            try upsert.run([.text(machineID), .text(session.id), .blob(data)])
        }
        for sessionID in changes.droppedPages {
            try dropPage(of: sessionID, on: machineID)
        }
        for (sessionID, page) in changes.itemPages {
            try writePage(page, of: sessionID, on: machineID)
        }
        for (sessionID, modules) in changes.modules {
            try replaceModules(modules, of: sessionID, on: machineID)
        }
        try writeGit(changes, of: machineID)
    }

    private func dropPage(of sessionID: String, on machineID: String) throws {
        try database.execute(
            "UPDATE session SET items_cached = 0, has_older_items = 0, items_scope = '' WHERE machine_id = ? AND id = ?",
            [.text(machineID), .text(sessionID)])
        try database.execute(
            "DELETE FROM item WHERE machine_id = ? AND session_id = ?", [.text(machineID), .text(sessionID)])
    }

    /// Writes page: a whole page replaces the one held, an amendment upserts its items into the page
    /// held and trims those before its oldest position, and is dropped when no page is held. An
    /// amendment of a page held of another scope drops that page, which no longer follows the store.
    private func writePage(_ page: CacheBatch.ItemPage, of sessionID: String, on machineID: String) throws {
        let key: [SQLValue] = [.text(machineID), .text(sessionID)]
        let held =
            "SELECT 1 FROM session WHERE machine_id = ? AND id = ?" + (page.replaces ? "" : " AND items_cached = 1")
        guard try database.exists(held, key) else { return }
        if !page.replaces, try !database.exists(held + " AND items_scope = ?", key + [.text(page.scope.cacheKey)]) {
            try dropPage(of: sessionID, on: machineID)
            return
        }
        try database.execute(
            """
            UPDATE session SET items_cached = 1, has_older_items = ?, opened_at = ?, items_scope = ?
            WHERE machine_id = ? AND id = ?
            """,
            [
                .integer(page.hasOlder ? 1 : 0), .integer(page.openedAt.milliseconds), .text(page.scope.cacheKey),
                .text(machineID), .text(sessionID),
            ])
        if page.replaces {
            try database.execute(
                "DELETE FROM item WHERE machine_id = ? AND session_id = ?", [.text(machineID), .text(sessionID)])
        } else if let oldest = page.oldestPosition {
            try database.execute(
                "DELETE FROM item WHERE machine_id = ? AND session_id = ? AND position < ?",
                [.text(machineID), .text(sessionID), .integer(oldest)])
        }
        let upsert = try database.prepare(
            "INSERT OR REPLACE INTO item (machine_id, session_id, id, position, data) VALUES (?, ?, ?, ?, ?)")
        for item in page.items {
            let data = try seal.seal(item, ["item", machineID, sessionID, item.id, String(item.position)])
            try upsert.run([.text(machineID), .text(sessionID), .text(item.id), .integer(item.position), .blob(data)])
        }
    }

    private func replaceModules(_ modules: [Hubloo_V1_ModuleState], of sessionID: String, on machineID: String)
        throws
    {
        let held = "SELECT 1 FROM session WHERE machine_id = ? AND id = ?"
        guard try database.exists(held, [.text(machineID), .text(sessionID)]) else { return }
        try database.execute(
            "DELETE FROM module WHERE machine_id = ? AND session_id = ?", [.text(machineID), .text(sessionID)])
        let insert = try database.prepare(
            "INSERT OR REPLACE INTO module (machine_id, session_id, module_id, data) VALUES (?, ?, ?, ?)")
        for module in modules {
            let data = try seal.seal(module, ["module", machineID, sessionID, module.moduleID])
            try insert.run([.text(machineID), .text(sessionID), .text(module.moduleID), .blob(data)])
        }
    }

    /// Keeps the pages of the sessions opened most recently, across every machine.
    private func dropPagesOverLimit() throws {
        var dropped: [(machineID: String, sessionID: String)] = []
        try database.query(
            """
            SELECT machine_id, id FROM session WHERE items_cached = 1
            ORDER BY opened_at DESC, machine_id DESC, id DESC LIMIT -1 OFFSET ?
            """,
            [.integer(Int64(pageLimit))]
        ) { dropped.append(($0.text(0), $0.text(1))) }
        for page in dropped {
            try dropPage(of: page.sessionID, on: page.machineID)
        }
    }
}

extension SQLiteCache {
    /// Opens the cache of the app in its Caches directory, which the system may empty at any time,
    /// with its key in the keychain, in the group of the team of the app. The keychain needs the app
    /// to hold the keychain entitlement.
    public static func inCachesDirectory(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        keys: any CacheKeyStore = KeychainCacheKeyStore(
            accessGroup: KeychainAccessGroup.shared(in: Bundle.main.infoDictionary))
    ) async throws -> SQLiteCache {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let location = try location(in: caches, bundleIdentifier: bundleIdentifier)
        return try await SQLiteCache(path: location.path(percentEncoded: false), keys: keys)
    }

    /// The file of the cache under caches, in a folder of the app, created when missing: outside a
    /// sandbox the Caches directory is shared by every app.
    static func location(in caches: URL, bundleIdentifier: String?) throws -> URL {
        let directory = caches.appending(path: bundleIdentifier ?? "com.hubloo.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "Cache.sqlite", directoryHint: .notDirectory)
    }

    private static func open(_ path: String, seal: CacheSeal) throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: path)
        // A crash may lose the last writes but never corrupts the file in WAL mode: a cache can
        // afford it, and saves a sync per write.
        try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON")
        if try database.userVersion() != schemaVersion {
            try createSchema(database)
        }
        try checkKey(seal, database)
        return database
    }

    private static func createSchema(_ database: SQLiteDatabase) throws {
        var tables: [String] = []
        try database.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'") {
            tables.append($0.text(0))
        }
        try database.execute("PRAGMA foreign_keys = OFF")
        for table in tables {
            try database.execute("DROP TABLE \"\(table.replacingOccurrences(of: "\"", with: "\"\""))\"")
        }
        try database.execute("PRAGMA foreign_keys = ON")
        try database.execute(
            """
            CREATE TABLE meta (key_check BLOB NOT NULL);
            CREATE TABLE machine (
              id TEXT PRIMARY KEY,
              identity TEXT NOT NULL,
              cursor INTEGER NOT NULL
            );
            CREATE TABLE session (
              machine_id TEXT NOT NULL REFERENCES machine(id) ON DELETE CASCADE,
              id TEXT NOT NULL,
              data BLOB NOT NULL,
              items_cached INTEGER NOT NULL DEFAULT 0,
              has_older_items INTEGER NOT NULL DEFAULT 0,
              opened_at INTEGER NOT NULL DEFAULT 0,
              items_scope TEXT NOT NULL DEFAULT '',
              PRIMARY KEY (machine_id, id)
            );
            CREATE TABLE item (
              machine_id TEXT NOT NULL,
              session_id TEXT NOT NULL,
              id TEXT NOT NULL,
              position INTEGER NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY (machine_id, session_id, id),
              FOREIGN KEY (machine_id, session_id) REFERENCES session(machine_id, id) ON DELETE CASCADE
            );
            CREATE TABLE module (
              machine_id TEXT NOT NULL,
              session_id TEXT NOT NULL,
              module_id TEXT NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY (machine_id, session_id, module_id),
              FOREIGN KEY (machine_id, session_id) REFERENCES session(machine_id, id) ON DELETE CASCADE
            );
            """)
        try createGitTables(database)
        try database.execute("PRAGMA user_version = \(schemaVersion)")
    }

    /// Erases what the cache holds when the key is not the one it was sealed with: a key lost and
    /// created again opens none of its records.
    private static func checkKey(_ seal: CacheSeal, _ database: SQLiteDatabase) throws {
        var check: Data?
        try database.query("SELECT key_check FROM meta") { check = $0.blob(0) }
        if let check, (try? seal.open(check, ["key-check"])) != nil { return }
        try database.execute("DELETE FROM machine; DELETE FROM meta")
        try database.execute("INSERT INTO meta (key_check) VALUES (?)", [.blob(seal.seal(Data(), ["key-check"]))])
    }
}

/// CacheSeal seals the records of a cache with AES-GCM, each bound to the identifiers of its row so
/// that a record copied onto another row does not open.
struct CacheSeal: Sendable {
    let key: SymmetricKey

    func seal(_ data: Data, _ row: [String]) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, authenticating: Self.authenticated(row))
        guard let combined = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined
    }

    func open(_ data: Data, _ row: [String]) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Self.authenticated(row))
    }

    func seal(_ message: some SwiftProtobuf.Message, _ row: [String]) throws -> Data {
        try seal(message.serializedData(), row)
    }

    func open<M: SwiftProtobuf.Message>(_: M.Type, _ data: Data, _ row: [String]) throws -> M {
        try M(serializedBytes: open(data, row))
    }

    /// The identifiers of a row, each prefixed with its length, so that no two rows read the same.
    static func authenticated(_ row: [String]) -> Data {
        var data = Data()
        for part in row {
            let bytes = Data(part.utf8)
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        return data
    }
}

extension Date {
    /// The milliseconds since 1970: the precision the cache keeps, which also holds distantPast.
    fileprivate var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }

    fileprivate init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}
