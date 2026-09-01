import Domain
import Foundation
import SQLite3

public enum DatabaseError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidLocation
    case openFailed(code: Int32, message: String)
    case statementFailed(code: Int32, message: String, sql: String)
    case bindingFailed(code: Int32, message: String)
    case migrationFailed(fromVersion: Int, underlying: String)
    case unsupportedSchema(found: Int, supported: Int)
    case duplicateValue(field: String)
    case invalidRecord(String)
    case missingRecord(String)

    public var description: String {
        switch self {
        case .invalidLocation:
            "The database location is not a file URL."
        case let .openFailed(code, message):
            "SQLite open failed (\(code)): \(message)"
        case let .statementFailed(code, message, sql):
            "SQLite statement failed (\(code)): \(message); SQL: \(sql)"
        case let .bindingFailed(code, message):
            "SQLite value binding failed (\(code)): \(message)"
        case let .migrationFailed(version, underlying):
            "Database migration from version \(version) failed: \(underlying)"
        case let .unsupportedSchema(found, supported):
            "Database schema \(found) is newer than supported schema \(supported)."
        case let .duplicateValue(field):
            "A record with the same \(field) already exists."
        case let .invalidRecord(reason):
            "Invalid database record: \(reason)"
        case let .missingRecord(record):
            "Database record not found: \(record)"
        }
    }

    public var appError: AppError {
        switch self {
        case .migrationFailed, .unsupportedSchema:
            .database(.migrationFailed)
        case let .statementFailed(code, _, _) where code == SQLITE_CORRUPT || code == SQLITE_NOTADB:
            .database(.corrupt)
        case .duplicateValue, .invalidRecord:
            .database(.constraintViolation)
        case let .statementFailed(code, _, _) where code & 0xFF == SQLITE_CONSTRAINT:
            .database(.constraintViolation)
        default:
            .database(.unavailable)
        }
    }
}

enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    var int64: Int64? {
        guard case let .integer(value) = self else { return nil }
        return value
    }

    var double: Double? {
        switch self {
        case let .real(value): value
        case let .integer(value): Double(value)
        default: nil
        }
    }

    var string: String? {
        guard case let .text(value) = self else { return nil }
        return value
    }
}

struct SQLiteRow: Sendable {
    private let storage: [String: SQLiteValue]

    init(storage: [String: SQLiteValue]) {
        self.storage = storage
    }

    subscript(_ column: String) -> SQLiteValue {
        storage[column] ?? .null
    }
}

/// This reference never leaves `DatabaseWriter`; actor isolation is its synchronization boundary.
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private var transactionDepth = 0
    private var savepointSequence = 0

    init(path: String) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &database, flags, nil)
        guard result == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) }
                ?? "SQLite did not return an error message"
            if let database { sqlite3_close_v2(database) }
            throw DatabaseError.openFailed(code: result, message: message)
        }

        handle = database
        sqlite3_extended_result_codes(database, 1)
        sqlite3_busy_timeout(database, 5_000)
        do {
            try execute("PRAGMA foreign_keys = ON")
            try execute("PRAGMA journal_mode = WAL")
            try execute("PRAGMA synchronous = NORMAL")
        } catch {
            sqlite3_close_v2(database)
            handle = nil
            throw error
        }
    }

    deinit {
        if let handle {
            sqlite3_close_v2(handle)
        }
    }

    func userVersion() throws -> Int {
        Int(try scalarInt("PRAGMA user_version") ?? 0)
    }

    func setUserVersion(_ version: Int) throws {
        try execute("PRAGMA user_version = \(version)")
    }

    /// Creates a transactionally consistent SQLite snapshot without copying WAL/SHM files.
    func backup(to destinationURL: URL) throws {
        guard destinationURL.isFileURL else { throw DatabaseError.invalidLocation }
        guard let handle else {
            throw DatabaseError.openFailed(code: SQLITE_MISUSE, message: "Connection is closed")
        }
        var destination: OpaquePointer?
        let openResult = sqlite3_open_v2(
            destinationURL.path,
            &destination,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard openResult == SQLITE_OK, let destination else {
            let message = destination.map { String(cString: sqlite3_errmsg($0)) }
                ?? "SQLite did not return an error message"
            if let destination { sqlite3_close_v2(destination) }
            throw DatabaseError.openFailed(code: openResult, message: message)
        }
        defer { sqlite3_close_v2(destination) }

        guard let backup = sqlite3_backup_init(destination, "main", handle, "main") else {
            throw DatabaseError.openFailed(
                code: sqlite3_errcode(destination),
                message: String(cString: sqlite3_errmsg(destination))
            )
        }
        let stepResult = sqlite3_backup_step(backup, -1)
        let finishResult = sqlite3_backup_finish(backup)
        guard stepResult == SQLITE_DONE, finishResult == SQLITE_OK else {
            let code = finishResult == SQLITE_OK ? stepResult : finishResult
            throw DatabaseError.openFailed(
                code: code,
                message: String(cString: sqlite3_errmsg(destination))
            )
        }
    }

    func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)

        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw statementError(code: result, sql: sql)
        }
    }

    func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)

        var rows: [SQLiteRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else {
                throw statementError(code: result, sql: sql)
            }

            var values: [String: SQLiteValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                guard let rawName = sqlite3_column_name(statement, index) else { continue }
                values[String(cString: rawName)] = value(in: statement, at: index)
            }
            rows.append(SQLiteRow(storage: values))
        }
    }

    func scalarInt(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int64? {
        try queryWithFirstIntegerColumn(sql, bindings: bindings)
    }

    func scalarText(_ sql: String, bindings: [SQLiteValue] = []) throws -> String? {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw statementError(code: result, sql: sql) }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: pointer)
    }

    private func queryWithFirstIntegerColumn(
        _ sql: String,
        bindings: [SQLiteValue]
    ) throws -> Int64? {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else {
            throw statementError(code: result, sql: sql)
        }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    func lastInsertedRowID() -> Int64 {
        guard let handle else { return 0 }
        return sqlite3_last_insert_rowid(handle)
    }

    func changes() -> Int {
        guard let handle else { return 0 }
        return Int(sqlite3_changes(handle))
    }

    func tableExists(_ table: String) throws -> Bool {
        try scalarInt(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?",
            bindings: [.text(table)]
        ) == 1
    }

    func columnExists(_ column: String, in table: String) throws -> Bool {
        let safeTable = table.replacingOccurrences(of: "\"", with: "\"\"")
        let rows = try query("PRAGMA table_info(\"\(safeTable)\")")
        return rows.contains { $0["name"].string?.caseInsensitiveCompare(column) == .orderedSame }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        let savepoint: String?
        if transactionDepth == 0 {
            savepoint = nil
            try execute("BEGIN IMMEDIATE")
        } else {
            savepointSequence += 1
            let name = "ehviewer_nested_\(savepointSequence)"
            savepoint = name
            try execute("SAVEPOINT \(name)")
        }
        transactionDepth += 1

        do {
            let result = try body()
            if let savepoint {
                try execute("RELEASE SAVEPOINT \(savepoint)")
            } else {
                try execute("COMMIT")
            }
            transactionDepth -= 1
            return result
        } catch {
            transactionDepth -= 1
            if let savepoint {
                try? execute("ROLLBACK TO SAVEPOINT \(savepoint)")
                try? execute("RELEASE SAVEPOINT \(savepoint)")
            } else {
                try? execute("ROLLBACK")
            }
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else {
            throw DatabaseError.openFailed(code: SQLITE_MISUSE, message: "Connection is closed")
        }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            throw statementError(code: result, sql: sql)
        }
        return statement
    }

    private func bind(_ values: [SQLiteValue], to statement: OpaquePointer) throws {
        let expected = Int(sqlite3_bind_parameter_count(statement))
        guard expected == values.count else {
            throw DatabaseError.bindingFailed(
                code: SQLITE_MISUSE,
                message: "Expected \(expected) values, received \(values.count)"
            )
        }

        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .null:
                result = sqlite3_bind_null(statement, index)
            case let .integer(value):
                result = sqlite3_bind_int64(statement, index, value)
            case let .real(value):
                result = sqlite3_bind_double(statement, index, value)
            case let .text(value):
                result = value.withCString { pointer in
                    sqlite3_bind_text(statement, index, pointer, -1, Self.transientDestructor)
                }
            case let .blob(value):
                result = value.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(
                        statement,
                        index,
                        bytes.baseAddress,
                        Int32(bytes.count),
                        Self.transientDestructor
                    )
                }
            }
            guard result == SQLITE_OK else {
                throw DatabaseError.bindingFailed(code: result, message: errorMessage)
            }
        }
    }

    private func value(in statement: OpaquePointer, at index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            return sqlite3_column_text(statement, index).map { .text(String(cString: $0)) } ?? .null
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(statement, index) else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index))))
        default:
            return .null
        }
    }

    private func statementError(code: Int32, sql: String) -> DatabaseError {
        .statementFailed(code: code, message: errorMessage, sql: sql)
    }

    private var errorMessage: String {
        handle.map { String(cString: sqlite3_errmsg($0)) }
            ?? "SQLite did not return an error message"
    }

    private static var transientDestructor: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}

extension Optional where Wrapped == String {
    var sqliteValue: SQLiteValue {
        map(SQLiteValue.text) ?? .null
    }
}

extension Optional where Wrapped == Int64 {
    var sqliteValue: SQLiteValue {
        map(SQLiteValue.integer) ?? .null
    }
}
