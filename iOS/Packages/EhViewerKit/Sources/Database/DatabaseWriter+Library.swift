import Domain

public extension DatabaseWriter {
    // MARK: Gallery tags

    func galleryTags(gid: Int64) throws -> GalleryTagsRecord? {
        try connection.query(
            "SELECT * FROM Gallery_Tags WHERE GID = ? LIMIT 1",
            bindings: [.integer(gid)]
        ).first.map(Self.makeGalleryTags)
    }

    func allGalleryTags() throws -> [GalleryTagsRecord] {
        try connection.query("SELECT * FROM Gallery_Tags ORDER BY GID ASC").map(Self.makeGalleryTags)
    }

    func upsertGalleryTags(_ tags: GalleryTagsRecord) throws {
        guard tags.gid >= 0 else {
            throw DatabaseError.invalidRecord("gallery-tags gid must be non-negative")
        }
        try connection.execute(
            """
            INSERT INTO Gallery_Tags (
                GID, ROWS, ARTIST, COSPLAYER, CHARACTER, FEMALE, "GROUP", LANGUAGE, MALE,
                MISC, MIXED, OTHER, PARODY, RECLASS, CREATE_TIME, UPDATE_TIME
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(GID) DO UPDATE SET
                ROWS = excluded.ROWS,
                ARTIST = excluded.ARTIST,
                COSPLAYER = excluded.COSPLAYER,
                CHARACTER = excluded.CHARACTER,
                FEMALE = excluded.FEMALE,
                "GROUP" = excluded."GROUP",
                LANGUAGE = excluded.LANGUAGE,
                MALE = excluded.MALE,
                MISC = excluded.MISC,
                MIXED = excluded.MIXED,
                OTHER = excluded.OTHER,
                PARODY = excluded.PARODY,
                RECLASS = excluded.RECLASS,
                CREATE_TIME = COALESCE(Gallery_Tags.CREATE_TIME, excluded.CREATE_TIME),
                UPDATE_TIME = excluded.UPDATE_TIME
            """,
            bindings: [
                .integer(tags.gid),
                tags.rows.sqliteValue,
                tags.artist.sqliteValue,
                tags.cosplayer.sqliteValue,
                tags.character.sqliteValue,
                tags.female.sqliteValue,
                tags.group.sqliteValue,
                tags.language.sqliteValue,
                tags.male.sqliteValue,
                tags.misc.sqliteValue,
                tags.mixed.sqliteValue,
                tags.other.sqliteValue,
                tags.parody.sqliteValue,
                tags.reclass.sqliteValue,
                tags.createdAt.sqliteValue,
                tags.updatedAt.sqliteValue
            ]
        )
    }

    @discardableResult
    func deleteGalleryTags(gid: Int64) throws -> Bool {
        try connection.execute("DELETE FROM Gallery_Tags WHERE GID = ?", bindings: [.integer(gid)])
        return connection.changes() > 0
    }

    // MARK: History

    func history(limit: Int? = nil) throws -> [HistoryRecord] {
        var sql = """
            SELECT \(DatabaseMappings.galleryColumns), MODE, TIME
            FROM HISTORY ORDER BY TIME DESC, GID DESC
            """
        var bindings: [SQLiteValue] = []
        if let limit {
            guard limit >= 0 else { throw DatabaseError.invalidRecord("history limit cannot be negative") }
            sql += " LIMIT ?"
            bindings.append(.integer(Int64(limit)))
        }
        return try connection.query(sql, bindings: bindings).map(Self.makeHistory)
    }

    func history(gid: Int64) throws -> HistoryRecord? {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), MODE, TIME
            FROM HISTORY WHERE GID = ? LIMIT 1
            """,
            bindings: [.integer(gid)]
        ).first.map(Self.makeHistory)
    }

    /// Adds or refreshes a history entry and trims old rows in the same transaction.
    func upsertHistory(_ record: HistoryRecord, maximumCount: Int = 100) throws {
        let galleryValues = try DatabaseMappings.galleryValues(record.gallery)
        let retainedCount = maximumCount < 1 ? 100 : maximumCount
        try connection.transaction {
            try connection.execute(
                """
                INSERT INTO HISTORY (
                    GID, TOKEN, TITLE, TITLE_JPN, THUMB, CATEGORY, POSTED, UPLOADER, RATING,
                    SIMPLE_LANGUAGE, MODE, TIME
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(GID) DO UPDATE SET
                    TOKEN = excluded.TOKEN,
                    TITLE = excluded.TITLE,
                    TITLE_JPN = excluded.TITLE_JPN,
                    THUMB = excluded.THUMB,
                    CATEGORY = excluded.CATEGORY,
                    POSTED = excluded.POSTED,
                    UPLOADER = excluded.UPLOADER,
                    RATING = excluded.RATING,
                    SIMPLE_LANGUAGE = excluded.SIMPLE_LANGUAGE,
                    MODE = excluded.MODE,
                    TIME = excluded.TIME
                """,
                bindings: galleryValues + [.integer(Int64(record.mode)), .integer(record.time)]
            )
            try connection.execute(
                """
                DELETE FROM HISTORY WHERE GID IN (
                    SELECT GID FROM HISTORY ORDER BY TIME DESC, GID DESC LIMIT -1 OFFSET ?
                )
                """,
                bindings: [.integer(Int64(retainedCount))]
            )
        }
    }

    @discardableResult
    func deleteHistory(gid: Int64) throws -> Bool {
        try connection.execute("DELETE FROM HISTORY WHERE GID = ?", bindings: [.integer(gid)])
        return connection.changes() > 0
    }

    func clearHistory() throws {
        try connection.execute("DELETE FROM HISTORY")
    }

    // MARK: Local favorites

    func localFavorites() throws -> [LocalFavoriteRecord] {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), TIME
            FROM LOCAL_FAVORITES ORDER BY TIME DESC, GID DESC
            """
        ).map(Self.makeLocalFavorite)
    }

    func localFavorite(gid: Int64) throws -> LocalFavoriteRecord? {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), TIME
            FROM LOCAL_FAVORITES WHERE GID = ? LIMIT 1
            """,
            bindings: [.integer(gid)]
        ).first.map(Self.makeLocalFavorite)
    }

    func searchLocalFavorites(titleContaining query: String) throws -> [LocalFavoriteRecord] {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), TIME
            FROM LOCAL_FAVORITES
            WHERE TITLE LIKE ? ESCAPE '\\'
            ORDER BY TIME DESC, GID DESC
            """,
            bindings: [.text(DatabaseMappings.escapedLikePattern(query))]
        ).map(Self.makeLocalFavorite)
    }

    func upsertLocalFavorite(_ favorite: LocalFavoriteRecord) throws {
        let galleryValues = try DatabaseMappings.galleryValues(favorite.gallery)
        try connection.execute(
            """
            INSERT INTO LOCAL_FAVORITES (
                GID, TOKEN, TITLE, TITLE_JPN, THUMB, CATEGORY, POSTED, UPLOADER, RATING,
                SIMPLE_LANGUAGE, TIME
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(GID) DO UPDATE SET
                TOKEN = excluded.TOKEN,
                TITLE = excluded.TITLE,
                TITLE_JPN = excluded.TITLE_JPN,
                THUMB = excluded.THUMB,
                CATEGORY = excluded.CATEGORY,
                POSTED = excluded.POSTED,
                UPLOADER = excluded.UPLOADER,
                RATING = excluded.RATING,
                SIMPLE_LANGUAGE = excluded.SIMPLE_LANGUAGE,
                TIME = excluded.TIME
            """,
            bindings: galleryValues + [.integer(favorite.time)]
        )
    }

    @discardableResult
    func deleteLocalFavorite(gid: Int64) throws -> Bool {
        try connection.execute("DELETE FROM LOCAL_FAVORITES WHERE GID = ?", bindings: [.integer(gid)])
        return connection.changes() > 0
    }

    func containsLocalFavorite(gid: Int64) throws -> Bool {
        try connection.scalarInt(
            "SELECT COUNT(*) FROM LOCAL_FAVORITES WHERE GID = ?",
            bindings: [.integer(gid)]
        ) == 1
    }

    // MARK: Reader bookmarks

    func bookmarks() throws -> [BookmarkRecord] {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), PAGE, TIME
            FROM BOOKMARKS ORDER BY TIME DESC, GID DESC
            """
        ).map(Self.makeBookmark)
    }

    func bookmark(gid: Int64) throws -> BookmarkRecord? {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), PAGE, TIME
            FROM BOOKMARKS WHERE GID = ? LIMIT 1
            """,
            bindings: [.integer(gid)]
        ).first.map(Self.makeBookmark)
    }

    func upsertBookmark(_ bookmark: BookmarkRecord) throws {
        guard bookmark.page >= 0 else {
            throw DatabaseError.invalidRecord("bookmark page must be non-negative")
        }
        let galleryValues = try DatabaseMappings.galleryValues(bookmark.gallery)
        try connection.execute(
            """
            INSERT INTO BOOKMARKS (
                GID, TOKEN, TITLE, TITLE_JPN, THUMB, CATEGORY, POSTED, UPLOADER, RATING,
                SIMPLE_LANGUAGE, PAGE, TIME
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(GID) DO UPDATE SET
                TOKEN = excluded.TOKEN,
                TITLE = excluded.TITLE,
                TITLE_JPN = excluded.TITLE_JPN,
                THUMB = excluded.THUMB,
                CATEGORY = excluded.CATEGORY,
                POSTED = excluded.POSTED,
                UPLOADER = excluded.UPLOADER,
                RATING = excluded.RATING,
                SIMPLE_LANGUAGE = excluded.SIMPLE_LANGUAGE,
                PAGE = excluded.PAGE,
                TIME = excluded.TIME
            """,
            bindings: galleryValues + [.integer(Int64(bookmark.page)), .integer(bookmark.time)]
        )
    }

    @discardableResult
    func deleteBookmark(gid: Int64) throws -> Bool {
        try connection.execute("DELETE FROM BOOKMARKS WHERE GID = ?", bindings: [.integer(gid)])
        return connection.changes() > 0
    }

    private static func makeGalleryTags(_ row: SQLiteRow) -> GalleryTagsRecord {
        var value = GalleryTagsRecord(gid: row["GID"].int64 ?? -1)
        value.rows = row["ROWS"].string
        value.artist = row["ARTIST"].string
        value.cosplayer = row["COSPLAYER"].string
        value.character = row["CHARACTER"].string
        value.female = row["FEMALE"].string
        value.group = row["GROUP"].string
        value.language = row["LANGUAGE"].string
        value.male = row["MALE"].string
        value.misc = row["MISC"].string
        value.mixed = row["MIXED"].string
        value.other = row["OTHER"].string
        value.parody = row["PARODY"].string
        value.reclass = row["RECLASS"].string
        value.createdAt = row["CREATE_TIME"].int64
        value.updatedAt = row["UPDATE_TIME"].int64
        return value
    }

    private static func makeHistory(_ row: SQLiteRow) -> HistoryRecord {
        HistoryRecord(
            gallery: DatabaseMappings.gallery(from: row),
            mode: Int(row["MODE"].int64 ?? 0),
            time: row["TIME"].int64 ?? 0
        )
    }

    private static func makeLocalFavorite(_ row: SQLiteRow) -> LocalFavoriteRecord {
        LocalFavoriteRecord(
            gallery: DatabaseMappings.gallery(from: row),
            time: row["TIME"].int64 ?? 0
        )
    }

    private static func makeBookmark(_ row: SQLiteRow) -> BookmarkRecord {
        BookmarkRecord(
            gallery: DatabaseMappings.gallery(from: row),
            page: Int(row["PAGE"].int64 ?? 0),
            time: row["TIME"].int64 ?? 0
        )
    }
}
