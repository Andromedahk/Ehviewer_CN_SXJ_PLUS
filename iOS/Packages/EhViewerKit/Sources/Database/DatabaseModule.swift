import Domain
import Foundation

public enum DatabaseModule {
    public static let name = "Database"
    public static let schemaVersion = 9

    /// The production database lives with the rest of the app-managed library, outside Files.
    public static func applicationDatabaseURL(
        fileManager: FileManager = .default
    ) throws -> URL {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = applicationSupport
            .appendingPathComponent("EhViewer", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("eh.db", isDirectory: false)
    }

    /// Performs a structural check before a received database replaces the live store. Schema
    /// migration still happens through DatabaseWriter after installation.
    public static func validateMigrationSnapshot(at url: URL) throws {
        guard url.isFileURL else { throw DatabaseError.invalidLocation }
        let connection = try SQLiteConnection(path: url.path)
        let version = try connection.userVersion()
        guard version <= schemaVersion else {
            throw DatabaseError.unsupportedSchema(found: version, supported: schemaVersion)
        }
        guard try connection.scalarText("PRAGMA quick_check") == "ok" else {
            throw DatabaseError.invalidRecord("SQLite quick_check failed")
        }
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}

/// The single owner of the SQLite connection.
///
/// All public methods are actor-isolated, so a caller can freely use this type from multiple
/// tasks without sharing statements or a connection concurrently. SQLite is additionally opened
/// in full-mutex mode and uses a busy timeout to cooperate with backup/inspection connections.
public actor DatabaseWriter {
    let connection: SQLiteConnection
    private let logger: any AppLogger

    /// Creates a migrated in-memory store. This is intended for previews and tests.
    public init(logger: any AppLogger = NoopLogger()) {
        do {
            let connection = try SQLiteConnection(path: ":memory:")
            try DatabaseMigrator.migrate(connection)
            self.connection = connection
            self.logger = logger
        } catch {
            preconditionFailure("Unable to create the in-memory database: \(error)")
        }
    }

    /// Opens (or creates) a durable database and migrates it before returning.
    public init(url: URL, logger: any AppLogger = NoopLogger()) throws {
        guard url.isFileURL else {
            throw DatabaseError.invalidLocation
        }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let connection = try SQLiteConnection(path: url.path)
        let startingVersion = try connection.userVersion()
        do {
            try DatabaseMigrator.migrate(connection)
        } catch let error as DatabaseError {
            if case .unsupportedSchema = error {
                throw error
            }
            throw DatabaseError.migrationFailed(
                fromVersion: startingVersion,
                underlying: error.description
            )
        } catch {
            throw DatabaseError.migrationFailed(
                fromVersion: startingVersion,
                underlying: String(describing: error)
            )
        }
        self.connection = connection
        self.logger = logger
    }

    /// Re-runs the idempotent migration check. Useful after restoring a database file.
    public func migrate() throws {
        do {
            try DatabaseMigrator.migrate(connection)
            logger.debug("Database schema is ready", metadata: [
                "schema_version": String(DatabaseModule.schemaVersion)
            ])
        } catch {
            logger.error("Database migration failed", metadata: [
                "error_type": String(describing: type(of: error))
            ])
            throw error
        }
    }

    public func schemaVersion() throws -> Int {
        try connection.userVersion()
    }

    /// Exports a consistent single-file database while the live store remains open in WAL mode.
    public func exportMigrationSnapshot(to destinationURL: URL) throws {
        guard destinationURL.isFileURL else { throw DatabaseError.invalidLocation }
        let parent = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try connection.backup(to: destinationURL)
        logger.info("Database migration snapshot exported")
    }

    /// Runs a synchronous, actor-isolated unit of work in one SQLite transaction.
    ///
    /// Calls to the writer inside `operation` need no `await`. Throwing from the closure rolls the
    /// whole unit back. Nested calls use SQLite savepoints, which also makes repository helpers safe
    /// to compose inside a larger transaction.
    public func withTransaction<T: Sendable>(
        _ operation: @Sendable (isolated DatabaseWriter) throws -> T
    ) throws -> T {
        try connection.transaction {
            try operation(self)
        }
    }
}
