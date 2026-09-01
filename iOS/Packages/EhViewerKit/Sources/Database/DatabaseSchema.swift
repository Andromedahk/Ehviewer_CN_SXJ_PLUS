import Foundation

enum DatabaseMigrator {
    static let currentVersion = DatabaseModule.schemaVersion

    static func migrate(_ database: SQLiteConnection) throws {
        let startingVersion = try database.userVersion()
        guard startingVersion <= currentVersion else {
            throw DatabaseError.unsupportedSchema(
                found: startingVersion,
                supported: currentVersion
            )
        }

        try database.transaction {
            try database.execute(
                """
                CREATE TABLE IF NOT EXISTS SCHEMA_MIGRATIONS (
                    VERSION INTEGER PRIMARY KEY NOT NULL,
                    APPLIED_AT INTEGER NOT NULL
                )
                """
            )

            if startingVersion > 0 {
                for version in 1...startingVersion {
                    try record(version: version, in: database)
                }
            }

            if startingVersion < currentVersion {
                for version in (startingVersion + 1)...currentVersion {
                    try apply(version: version, to: database)
                    try database.setUserVersion(version)
                    try record(version: version, in: database)
                }
            }

            // These checks make an imported Android database tolerant of partially applied ALTERs.
            try ensureCurrentSchema(in: database)
            try createIndexes(in: database)
            try database.setUserVersion(currentVersion)
        }
    }

    private static func apply(version: Int, to database: SQLiteConnection) throws {
        switch version {
        case 1:
            try createVersionOneTables(in: database)
        case 2:
            try createFilterTable(in: database, includesEnabled: false)
        case 3:
            try createFilterTable(in: database, includesEnabled: false)
            try addColumn(
                "ENABLE",
                definition: "INTEGER DEFAULT 1",
                to: "FILTER",
                in: database
            )
        case 4:
            try createQuickSearchTable(in: database, includesPageRange: false)
            try addColumn(
                "PAGE_FROM",
                definition: "INTEGER NOT NULL DEFAULT -1",
                to: "QUICK_SEARCH",
                in: database
            )
            try addColumn(
                "PAGE_TO",
                definition: "INTEGER NOT NULL DEFAULT -1",
                to: "QUICK_SEARCH",
                in: database
            )
        case 5:
            try createBlacklistTable(in: database)
        case 6:
            try createGalleryTagsTable(in: database)
        case 7:
            try createDownloadsTable(in: database, includesArchiveURI: false)
            try addColumn("ARCHIVE_URI", definition: "TEXT", to: "DOWNLOADS", in: database)
        case 8:
            try createDirectoryBindingsTable(in: database, includesStorage: false)
            try addColumn(
                "STORAGE_TYPE",
                definition: "TEXT DEFAULT 'local'",
                to: "DOWNLOAD_DIRNAME",
                in: database
            )
            try addColumn(
                "STORAGE_PROFILE_ID",
                definition: "TEXT",
                to: "DOWNLOAD_DIRNAME",
                in: database
            )
        case 9:
            try addColumn("SIMPLE_TAGS", definition: "TEXT", to: "DOWNLOADS", in: database)
            try createLocalTagTables(in: database)
        default:
            throw DatabaseError.unsupportedSchema(found: version, supported: currentVersion)
        }
    }

    private static func record(version: Int, in database: SQLiteConnection) throws {
        let milliseconds = Int64(Date().timeIntervalSince1970 * 1_000)
        try database.execute(
            "INSERT OR IGNORE INTO SCHEMA_MIGRATIONS (VERSION, APPLIED_AT) VALUES (?, ?)",
            bindings: [.integer(Int64(version)), .integer(milliseconds)]
        )
    }

    private static func ensureCurrentSchema(in database: SQLiteConnection) throws {
        try createVersionOneTables(in: database)
        try createFilterTable(in: database, includesEnabled: true)
        try createBlacklistTable(in: database)
        try createGalleryTagsTable(in: database)

        try addColumn("ENABLE", definition: "INTEGER DEFAULT 1", to: "FILTER", in: database)
        try addColumn(
            "PAGE_FROM",
            definition: "INTEGER NOT NULL DEFAULT -1",
            to: "QUICK_SEARCH",
            in: database
        )
        try addColumn(
            "PAGE_TO",
            definition: "INTEGER NOT NULL DEFAULT -1",
            to: "QUICK_SEARCH",
            in: database
        )
        try addColumn("ARCHIVE_URI", definition: "TEXT", to: "DOWNLOADS", in: database)
        try addColumn("SIMPLE_TAGS", definition: "TEXT", to: "DOWNLOADS", in: database)
        try addColumn(
            "STORAGE_TYPE",
            definition: "TEXT DEFAULT 'local'",
            to: "DOWNLOAD_DIRNAME",
            in: database
        )
        try addColumn(
            "STORAGE_PROFILE_ID",
            definition: "TEXT",
            to: "DOWNLOAD_DIRNAME",
            in: database
        )
        try createLocalTagTables(in: database)
    }

    private static func createVersionOneTables(in database: SQLiteConnection) throws {
        try createDownloadsTable(in: database, includesArchiveURI: false)
        try createDownloadLabelsTable(in: database)
        try createDirectoryBindingsTable(in: database, includesStorage: false)
        try createHistoryTable(in: database)
        try createQuickSearchTable(in: database, includesPageRange: false)
        try createLocalFavoritesTable(in: database)
        try createBookmarksTable(in: database)
    }

    private static func createDownloadsTable(
        in database: SQLiteConnection,
        includesArchiveURI: Bool
    ) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS DOWNLOADS (
                GID INTEGER PRIMARY KEY NOT NULL,
                TOKEN TEXT,
                TITLE TEXT,
                TITLE_JPN TEXT,
                THUMB TEXT,
                CATEGORY INTEGER NOT NULL,
                POSTED TEXT,
                UPLOADER TEXT,
                RATING REAL NOT NULL,
                SIMPLE_LANGUAGE TEXT,
                STATE INTEGER NOT NULL,
                LEGACY INTEGER NOT NULL,
                TIME INTEGER NOT NULL,
                LABEL TEXT\(includesArchiveURI ? ",\nARCHIVE_URI TEXT" : "")
            )
            """
        )
    }

    private static func createDownloadLabelsTable(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS DOWNLOAD_LABELS (
                _id INTEGER PRIMARY KEY,
                LABEL TEXT,
                TIME INTEGER NOT NULL
            )
            """
        )
    }

    private static func createDirectoryBindingsTable(
        in database: SQLiteConnection,
        includesStorage: Bool
    ) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS DOWNLOAD_DIRNAME (
                GID INTEGER PRIMARY KEY NOT NULL,
                DIRNAME TEXT\(includesStorage ? ",\nSTORAGE_TYPE TEXT DEFAULT 'local',\nSTORAGE_PROFILE_ID TEXT" : "")
            )
            """
        )
    }

    private static func createHistoryTable(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS HISTORY (
                GID INTEGER PRIMARY KEY NOT NULL,
                TOKEN TEXT,
                TITLE TEXT,
                TITLE_JPN TEXT,
                THUMB TEXT,
                CATEGORY INTEGER NOT NULL,
                POSTED TEXT,
                UPLOADER TEXT,
                RATING REAL NOT NULL,
                SIMPLE_LANGUAGE TEXT,
                MODE INTEGER NOT NULL,
                TIME INTEGER NOT NULL
            )
            """
        )
    }

    private static func createQuickSearchTable(
        in database: SQLiteConnection,
        includesPageRange: Bool
    ) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS QUICK_SEARCH (
                _id INTEGER PRIMARY KEY,
                NAME TEXT,
                MODE INTEGER NOT NULL,
                CATEGORY INTEGER NOT NULL,
                KEYWORD TEXT,
                ADVANCE_SEARCH INTEGER NOT NULL,
                MIN_RATING INTEGER NOT NULL\(includesPageRange ? ",\nPAGE_FROM INTEGER NOT NULL DEFAULT -1,\nPAGE_TO INTEGER NOT NULL DEFAULT -1" : ""),
                TIME INTEGER NOT NULL
            )
            """
        )
    }

    private static func createLocalFavoritesTable(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS LOCAL_FAVORITES (
                GID INTEGER PRIMARY KEY NOT NULL,
                TOKEN TEXT,
                TITLE TEXT,
                TITLE_JPN TEXT,
                THUMB TEXT,
                CATEGORY INTEGER NOT NULL,
                POSTED TEXT,
                UPLOADER TEXT,
                RATING REAL NOT NULL,
                SIMPLE_LANGUAGE TEXT,
                TIME INTEGER NOT NULL
            )
            """
        )
    }

    private static func createBookmarksTable(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS BOOKMARKS (
                GID INTEGER PRIMARY KEY NOT NULL,
                TOKEN TEXT,
                TITLE TEXT,
                TITLE_JPN TEXT,
                THUMB TEXT,
                CATEGORY INTEGER NOT NULL,
                POSTED TEXT,
                UPLOADER TEXT,
                RATING REAL NOT NULL,
                SIMPLE_LANGUAGE TEXT,
                PAGE INTEGER NOT NULL,
                TIME INTEGER NOT NULL
            )
            """
        )
    }

    private static func createFilterTable(
        in database: SQLiteConnection,
        includesEnabled: Bool
    ) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS FILTER (
                _id INTEGER PRIMARY KEY,
                MODE INTEGER NOT NULL,
                TEXT TEXT\(includesEnabled ? ",\nENABLE INTEGER DEFAULT 1" : "")
            )
            """
        )
    }

    private static func createBlacklistTable(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS Black_List (
                _id INTEGER PRIMARY KEY AUTOINCREMENT,
                BADGAYNAME TEXT,
                REASON TEXT,
                ANGRYWITH TEXT,
                ADD_TIME TEXT,
                MODE INTEGER
            )
            """
        )
    }

    private static func createGalleryTagsTable(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS Gallery_Tags (
                GID INTEGER PRIMARY KEY NOT NULL,
                ROWS TEXT,
                ARTIST TEXT,
                COSPLAYER TEXT,
                CHARACTER TEXT,
                FEMALE TEXT,
                "GROUP" TEXT,
                LANGUAGE TEXT,
                MALE TEXT,
                MISC TEXT,
                MIXED TEXT,
                OTHER TEXT,
                PARODY TEXT,
                RECLASS TEXT,
                CREATE_TIME INTEGER,
                UPDATE_TIME INTEGER
            )
            """
        )
    }

    private static func createLocalTagTables(in database: SQLiteConnection) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS LOCAL_TAG (
                GID INTEGER NOT NULL,
                QUALIFIED TEXT NOT NULL,
                NAMESPACE TEXT NOT NULL,
                VALUE TEXT NOT NULL,
                PRIMARY KEY (GID, QUALIFIED)
            ) WITHOUT ROWID
            """
        )
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS LOCAL_TAG_SEARCH (
                GID INTEGER PRIMARY KEY NOT NULL,
                SEARCH_TEXT TEXT NOT NULL
            )
            """
        )
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS LOCAL_TAG_UPDATE_TASK (
                ID INTEGER PRIMARY KEY NOT NULL,
                MODE INTEGER NOT NULL,
                STATE INTEGER NOT NULL,
                TOTAL INTEGER NOT NULL DEFAULT 0,
                COMPLETED INTEGER NOT NULL DEFAULT 0,
                STATUS_TAGGED INTEGER NOT NULL DEFAULT 0,
                NEXT_POSITION INTEGER NOT NULL DEFAULT 0,
                CURRENT_GID INTEGER,
                ERROR TEXT,
                UPDATED_AT INTEGER NOT NULL
            )
            """
        )
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS LOCAL_TAG_UPDATE_ITEM (
                POSITION INTEGER PRIMARY KEY NOT NULL,
                GID INTEGER NOT NULL,
                TOKEN TEXT
            )
            """
        )
    }

    private static func addColumn(
        _ column: String,
        definition: String,
        to table: String,
        in database: SQLiteConnection
    ) throws {
        guard !(try database.columnExists(column, in: table)) else { return }
        try database.execute("ALTER TABLE \"\(table)\" ADD COLUMN \"\(column)\" \(definition)")
    }

    private static func createIndexes(in database: SQLiteConnection) throws {
        let statements = [
            "CREATE INDEX IF NOT EXISTS IDX_DOWNLOADS_TIME ON DOWNLOADS (TIME DESC)",
            "CREATE INDEX IF NOT EXISTS IDX_DOWNLOADS_STATE ON DOWNLOADS (STATE)",
            "CREATE INDEX IF NOT EXISTS IDX_DOWNLOADS_LABEL ON DOWNLOADS (LABEL)",
            "CREATE INDEX IF NOT EXISTS IDX_DOWNLOAD_LABELS_TIME ON DOWNLOAD_LABELS (TIME)",
            "CREATE INDEX IF NOT EXISTS IDX_HISTORY_TIME ON HISTORY (TIME DESC)",
            "CREATE INDEX IF NOT EXISTS IDX_QUICK_SEARCH_TIME ON QUICK_SEARCH (TIME)",
            "CREATE INDEX IF NOT EXISTS IDX_LOCAL_FAVORITES_TIME ON LOCAL_FAVORITES (TIME DESC)",
            "CREATE INDEX IF NOT EXISTS IDX_LOCAL_FAVORITES_TITLE ON LOCAL_FAVORITES (TITLE)",
            "CREATE INDEX IF NOT EXISTS IDX_BOOKMARKS_TIME ON BOOKMARKS (TIME DESC)",
            "CREATE INDEX IF NOT EXISTS IDX_FILTER_MODE_ENABLE ON FILTER (MODE, ENABLE)",
            "CREATE INDEX IF NOT EXISTS IDX_Black_List_BADGAYNAME ON Black_List (BADGAYNAME)",
            "CREATE INDEX IF NOT EXISTS IDX_LOCAL_TAG_QUALIFIED ON LOCAL_TAG (QUALIFIED, GID)",
            "CREATE INDEX IF NOT EXISTS IDX_LOCAL_TAG_VALUE ON LOCAL_TAG (VALUE, GID)"
        ]
        for statement in statements {
            try database.execute(statement)
        }
    }
}
