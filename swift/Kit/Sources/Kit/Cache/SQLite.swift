import Foundation
import SQLite3

/// SQLiteError is a failure of SQLite: its result code and message, which never hold a value bound
/// to a statement.
struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32
    let message: String

    var description: String { "sqlite error \(code): \(message)" }

    /// Whether the file is not a database, or a damaged one: the only failures worth deleting it.
    var isDamagedFile: Bool {
        let primary = code & 0xff
        return primary == SQLITE_NOTADB || primary == SQLITE_CORRUPT
    }
}

/// SQLValue is a value bound to a statement.
enum SQLValue {
    case integer(Int64)
    case text(String)
    case blob(Data)
}

/// SQLiteDatabase is a connection to a database of the system SQLite. It is not thread-safe: its
/// owner serialises its calls.
final class SQLiteDatabase {
    private let handle: OpaquePointer

    /// Opens the database at path, created when missing; ":memory:" opens one held in memory.
    init(path: String) throws {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(handle)
            throw SQLiteError(code: status, message: message)
        }
        self.handle = handle
        // Another connection writing waits a while rather than failing at once.
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Runs sql, one or more statements without parameters.
    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    /// Runs the statement sql with values bound to its parameters, in order.
    func execute(_ sql: String, _ values: [SQLValue]) throws {
        let statement = try prepare(sql)
        try statement.bind(values)
        while try statement.step() {}
    }

    /// Runs the query sql with values, handing each row to row.
    func query(_ sql: String, _ values: [SQLValue] = [], row: (SQLiteStatement) throws -> Void) throws {
        let statement = try prepare(sql)
        try statement.bind(values)
        while try statement.step() { try row(statement) }
    }

    /// Whether the query sql with values yields a row.
    func exists(_ sql: String, _ values: [SQLValue] = []) throws -> Bool {
        let statement = try prepare(sql)
        try statement.bind(values)
        return try statement.step()
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        guard let statement else { throw SQLiteError(code: SQLITE_MISUSE, message: "empty statement") }
        return SQLiteStatement(statement, database: self)
    }

    /// Runs body in one transaction, rolled back when it throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// The version of the schema, kept in the header of the file.
    func userVersion() throws -> Int64 {
        var version: Int64 = 0
        try query("PRAGMA user_version") { version = $0.integer(0) }
        return version
    }

    /// How many rows the last statement changed.
    var changes: Int { Int(sqlite3_changes(handle)) }

    func check(_ status: Int32) throws {
        guard status == SQLITE_OK || status == SQLITE_ROW || status == SQLITE_DONE else {
            throw SQLiteError(code: status, message: String(cString: sqlite3_errmsg(handle)))
        }
    }
}

/// SQLiteStatement is a prepared statement, finalized with it.
final class SQLiteStatement {
    // SQLite copies what is bound before the call returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let handle: OpaquePointer
    private let database: SQLiteDatabase

    fileprivate init(_ handle: OpaquePointer, database: SQLiteDatabase) {
        self.handle = handle
        self.database = database
    }

    deinit {
        sqlite3_finalize(handle)
    }

    /// Binds values to the parameters, in order, after a reset.
    func bind(_ values: [SQLValue]) throws {
        try database.check(sqlite3_reset(handle))
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .integer(let integer):
                try database.check(sqlite3_bind_int64(handle, index, integer))
            case .text(let text):
                try database.check(sqlite3_bind_text(handle, index, text, -1, Self.transient))
            case .blob(let data):
                let status = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(handle, index, bytes.baseAddress, Int32(bytes.count), Self.transient)
                }
                try database.check(status)
            }
        }
    }

    /// Runs the statement with values, to its end.
    func run(_ values: [SQLValue]) throws {
        try bind(values)
        while try step() {}
    }

    /// Steps the statement; true while it yields a row.
    func step() throws -> Bool {
        let status = sqlite3_step(handle)
        try database.check(status)
        return status == SQLITE_ROW
    }

    func integer(_ column: Int32) -> Int64 {
        sqlite3_column_int64(handle, column)
    }

    func text(_ column: Int32) -> String {
        sqlite3_column_text(handle, column).map { String(cString: $0) } ?? ""
    }

    func blob(_ column: Int32) -> Data {
        // The pointer first, then its size: SQLite documents that order.
        let bytes = sqlite3_column_blob(handle, column)
        let count = Int(sqlite3_column_bytes(handle, column))
        guard let bytes, count > 0 else { return Data() }
        return Data(bytes: bytes, count: count)
    }
}
