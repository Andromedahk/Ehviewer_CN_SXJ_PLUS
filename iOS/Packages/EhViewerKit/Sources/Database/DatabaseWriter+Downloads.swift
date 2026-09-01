import Domain
import Foundation

public extension DatabaseWriter {
    // MARK: Downloads

    func download(gid: Int64) throws -> DownloadInfo? {
        try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), SIMPLE_TAGS, STATE, LEGACY, TIME, LABEL, ARCHIVE_URI
            FROM DOWNLOADS WHERE GID = ? LIMIT 1
            """,
            bindings: [.integer(gid)]
        ).first.map(Self.makeDownload)
    }

    func downloads(state: DownloadState? = nil, label: String? = nil) throws -> [DownloadInfo] {
        var predicates: [String] = []
        var bindings: [SQLiteValue] = []
        if let state {
            predicates.append("STATE = ?")
            bindings.append(.integer(Int64(state.rawValue)))
        }
        if let label {
            predicates.append("LABEL = ?")
            bindings.append(.text(label))
        }
        let whereClause = predicates.isEmpty ? "" : " WHERE " + predicates.joined(separator: " AND ")
        let rows = try connection.query(
            """
            SELECT \(DatabaseMappings.galleryColumns), SIMPLE_TAGS, STATE, LEGACY, TIME, LABEL, ARCHIVE_URI
            FROM DOWNLOADS\(whereClause) ORDER BY TIME DESC, GID DESC
            """,
            bindings: bindings
        )
        return rows.map(Self.makeDownload)
    }

    func upsertDownload(_ download: DownloadInfo) throws {
        let galleryValues = try DatabaseMappings.galleryValues(download.gallery)
        let simpleTags = try download.simpleTags.map { tags -> String in
            let data = try JSONEncoder().encode(tags)
            guard let value = String(data: data, encoding: .utf8) else {
                throw DatabaseError.invalidRecord("download tags are not valid UTF-8")
            }
            return value
        }
        try connection.execute(
            """
            INSERT INTO DOWNLOADS (
                GID, TOKEN, TITLE, TITLE_JPN, THUMB, CATEGORY, POSTED, UPLOADER, RATING,
                SIMPLE_LANGUAGE, SIMPLE_TAGS, STATE, LEGACY, TIME, LABEL, ARCHIVE_URI
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                SIMPLE_TAGS = COALESCE(excluded.SIMPLE_TAGS, DOWNLOADS.SIMPLE_TAGS),
                STATE = excluded.STATE,
                LEGACY = excluded.LEGACY,
                TIME = excluded.TIME,
                LABEL = excluded.LABEL,
                ARCHIVE_URI = excluded.ARCHIVE_URI
            """,
            bindings: galleryValues + [
                simpleTags.sqliteValue,
                .integer(Int64(download.state.rawValue)),
                .integer(Int64(download.legacy)),
                .integer(download.time),
                download.label.sqliteValue,
                download.archiveUri.sqliteValue
            ]
        )
    }

    @discardableResult
    func updateDownloadState(gid: Int64, state: DownloadState) throws -> Bool {
        try connection.execute(
            "UPDATE DOWNLOADS SET STATE = ? WHERE GID = ?",
            bindings: [.integer(Int64(state.rawValue)), .integer(gid)]
        )
        return connection.changes() > 0
    }

    @discardableResult
    func recoverInterruptedDownloads() throws -> Int {
        try connection.execute(
            "UPDATE DOWNLOADS SET STATE = ? WHERE STATE IN (?, ?)",
            bindings: [
                .integer(Int64(DownloadState.none.rawValue)),
                .integer(Int64(DownloadState.waiting.rawValue)),
                .integer(Int64(DownloadState.downloading.rawValue))
            ]
        )
        return connection.changes()
    }

    @discardableResult
    func deleteDownload(gid: Int64, deleteDirectoryBinding: Bool = true) throws -> Bool {
        try connection.transaction {
            if deleteDirectoryBinding {
                try connection.execute(
                    "DELETE FROM DOWNLOAD_DIRNAME WHERE GID = ?",
                    bindings: [.integer(gid)]
                )
            }
            try connection.execute("DELETE FROM LOCAL_TAG WHERE GID = ?", bindings: [.integer(gid)])
            try connection.execute(
                "DELETE FROM LOCAL_TAG_SEARCH WHERE GID = ?",
                bindings: [.integer(gid)]
            )
            try connection.execute("DELETE FROM DOWNLOADS WHERE GID = ?", bindings: [.integer(gid)])
            return connection.changes() > 0
        }
    }

    func containsDownload(gid: Int64) throws -> Bool {
        try connection.scalarInt(
            "SELECT COUNT(*) FROM DOWNLOADS WHERE GID = ?",
            bindings: [.integer(gid)]
        ) == 1
    }

    func moveDownload(from sourceIndex: Int, to destinationIndex: Int) throws {
        try reorderRows(
            table: "DOWNLOADS",
            idColumn: "GID",
            ascending: false,
            from: sourceIndex,
            to: destinationIndex
        )
    }

    // MARK: Directory bindings

    func directoryBinding(gid: Int64) throws -> DownloadDirectoryBinding? {
        try connection.query(
            """
            SELECT GID, DIRNAME, STORAGE_TYPE, STORAGE_PROFILE_ID
            FROM DOWNLOAD_DIRNAME WHERE GID = ? LIMIT 1
            """,
            bindings: [.integer(gid)]
        ).first.map(Self.makeDirectoryBinding)
    }

    func upsertDirectoryBinding(_ binding: DownloadDirectoryBinding) throws {
        guard binding.gid >= 0 else {
            throw DatabaseError.invalidRecord("directory binding gid must be non-negative")
        }
        let storageType = binding.storageType.isEmpty
            ? DownloadDirectoryBinding.localStorageType
            : binding.storageType
        let profileID = storageType == DownloadDirectoryBinding.smbStorageType
            ? binding.storageProfileID
            : nil
        try connection.execute(
            """
            INSERT INTO DOWNLOAD_DIRNAME (GID, DIRNAME, STORAGE_TYPE, STORAGE_PROFILE_ID)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(GID) DO UPDATE SET
                DIRNAME = excluded.DIRNAME,
                STORAGE_TYPE = excluded.STORAGE_TYPE,
                STORAGE_PROFILE_ID = excluded.STORAGE_PROFILE_ID
            """,
            bindings: [
                .integer(binding.gid),
                binding.directoryName.sqliteValue,
                .text(storageType),
                profileID.sqliteValue
            ]
        )
    }

    func allDirectoryBindings() throws -> [DownloadDirectoryBinding] {
        try connection.query(
            """
            SELECT GID, DIRNAME, STORAGE_TYPE, STORAGE_PROFILE_ID
            FROM DOWNLOAD_DIRNAME ORDER BY GID ASC
            """
        ).map(Self.makeDirectoryBinding)
    }

    /// Restores the list row and its physical directory binding as one database transaction.
    /// Repeating this after process interruption is safe because both writes are upserts.
    func restoreDownload(
        _ download: DownloadInfo,
        directoryBinding: DownloadDirectoryBinding
    ) throws {
        try connection.transaction {
            try upsertDownload(download)
            try upsertDirectoryBinding(directoryBinding)
        }
    }

    func bindDownloadDirectory(gid: Int64, directoryName: String) throws {
        let existing = try directoryBinding(gid: gid)
        try upsertDirectoryBinding(
            DownloadDirectoryBinding(
                gid: gid,
                directoryName: directoryName,
                storageType: existing?.storageType ?? DownloadDirectoryBinding.localStorageType,
                storageProfileID: existing?.storageProfileID
            )
        )
    }

    func bindDownloadStorage(gid: Int64, storageType: String, profileID: String?) throws {
        let existing = try directoryBinding(gid: gid)
        try upsertDirectoryBinding(
            DownloadDirectoryBinding(
                gid: gid,
                directoryName: existing?.directoryName,
                storageType: storageType,
                storageProfileID: profileID
            )
        )
    }

    func finishedDirectoryBindings() throws -> [DownloadDirectoryBinding] {
        try connection.query(
            """
            SELECT B.GID, B.DIRNAME, B.STORAGE_TYPE, B.STORAGE_PROFILE_ID
            FROM DOWNLOAD_DIRNAME B
            INNER JOIN DOWNLOADS D ON D.GID = B.GID
            WHERE D.STATE = ? AND B.DIRNAME IS NOT NULL
            ORDER BY D.TIME DESC
            """,
            bindings: [.integer(Int64(DownloadState.finished.rawValue))]
        ).map(Self.makeDirectoryBinding)
    }

    @discardableResult
    func deleteDirectoryBinding(gid: Int64) throws -> Bool {
        try connection.execute("DELETE FROM DOWNLOAD_DIRNAME WHERE GID = ?", bindings: [.integer(gid)])
        return connection.changes() > 0
    }

    func clearDirectoryBindings() throws {
        try connection.execute("DELETE FROM DOWNLOAD_DIRNAME")
    }

    // MARK: Download labels

    func downloadLabels() throws -> [DownloadLabelRecord] {
        try connection.query(
            "SELECT _id, LABEL, TIME FROM DOWNLOAD_LABELS ORDER BY TIME ASC, _id ASC"
        ).map(Self.makeDownloadLabel)
    }

    @discardableResult
    func addDownloadLabel(_ label: String, time: Int64) throws -> DownloadLabelRecord {
        let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw DatabaseError.invalidRecord("download label cannot be empty")
        }
        guard try connection.scalarInt(
            "SELECT COUNT(*) FROM DOWNLOAD_LABELS WHERE LABEL = ?",
            bindings: [.text(normalized)]
        ) == 0 else {
            throw DatabaseError.duplicateValue(field: "download label")
        }
        try connection.execute(
            "INSERT INTO DOWNLOAD_LABELS (LABEL, TIME) VALUES (?, ?)",
            bindings: [.text(normalized), .integer(time)]
        )
        return DownloadLabelRecord(id: connection.lastInsertedRowID(), label: normalized, time: time)
    }

    func renameDownloadLabel(id: Int64, to newName: String) throws {
        let normalized = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw DatabaseError.invalidRecord("download label cannot be empty")
        }
        try connection.transaction {
            guard let existing = try connection.query(
                "SELECT LABEL FROM DOWNLOAD_LABELS WHERE _id = ? LIMIT 1",
                bindings: [.integer(id)]
            ).first else {
                throw DatabaseError.missingRecord("download label \(id)")
            }
            guard try connection.scalarInt(
                "SELECT COUNT(*) FROM DOWNLOAD_LABELS WHERE LABEL = ? AND _id <> ?",
                bindings: [.text(normalized), .integer(id)]
            ) == 0 else {
                throw DatabaseError.duplicateValue(field: "download label")
            }
            let oldName = existing["LABEL"].string
            try connection.execute(
                "UPDATE DOWNLOAD_LABELS SET LABEL = ? WHERE _id = ?",
                bindings: [.text(normalized), .integer(id)]
            )
            if let oldName {
                try connection.execute(
                    "UPDATE DOWNLOADS SET LABEL = ? WHERE LABEL = ?",
                    bindings: [.text(normalized), .text(oldName)]
                )
            }
        }
    }

    func deleteDownloadLabel(id: Int64, movingDownloadsTo replacement: String? = nil) throws {
        try connection.transaction {
            guard let row = try connection.query(
                "SELECT LABEL FROM DOWNLOAD_LABELS WHERE _id = ? LIMIT 1",
                bindings: [.integer(id)]
            ).first else { return }
            if let oldName = row["LABEL"].string {
                try connection.execute(
                    "UPDATE DOWNLOADS SET LABEL = ? WHERE LABEL = ?",
                    bindings: [replacement.sqliteValue, .text(oldName)]
                )
            }
            try connection.execute("DELETE FROM DOWNLOAD_LABELS WHERE _id = ?", bindings: [.integer(id)])
        }
    }

    func moveDownloadLabel(from sourceIndex: Int, to destinationIndex: Int) throws {
        try reorderRows(
            table: "DOWNLOAD_LABELS",
            idColumn: "_id",
            ascending: true,
            from: sourceIndex,
            to: destinationIndex
        )
    }

    private static func makeDownload(_ row: SQLiteRow) -> DownloadInfo {
        var value = DownloadInfo(gallery: DatabaseMappings.gallery(from: row))
        if let serialized = row["SIMPLE_TAGS"].string,
           let data = serialized.data(using: .utf8) {
            value.simpleTags = try? JSONDecoder().decode([String].self, from: data)
        }
        value.state = DownloadState(rawValue: Int(row["STATE"].int64 ?? 0))
        value.legacy = Int(row["LEGACY"].int64 ?? 0)
        value.time = row["TIME"].int64 ?? 0
        value.label = row["LABEL"].string
        value.archiveUri = row["ARCHIVE_URI"].string
        return value
    }

    private static func makeDirectoryBinding(_ row: SQLiteRow) -> DownloadDirectoryBinding {
        DownloadDirectoryBinding(
            gid: row["GID"].int64 ?? -1,
            directoryName: row["DIRNAME"].string,
            storageType: row["STORAGE_TYPE"].string ?? DownloadDirectoryBinding.localStorageType,
            storageProfileID: row["STORAGE_PROFILE_ID"].string
        )
    }

    private static func makeDownloadLabel(_ row: SQLiteRow) -> DownloadLabelRecord {
        DownloadLabelRecord(
            id: row["_id"].int64,
            label: row["LABEL"].string ?? "",
            time: row["TIME"].int64 ?? 0
        )
    }

    internal func reorderRows(
        table: String,
        idColumn: String,
        ascending: Bool,
        from sourceIndex: Int,
        to destinationIndex: Int
    ) throws {
        guard sourceIndex >= 0, destinationIndex >= 0 else {
            throw DatabaseError.invalidRecord("reorder indexes must be non-negative")
        }
        guard sourceIndex != destinationIndex else { return }

        try connection.transaction {
            let order = ascending ? "ASC" : "DESC"
            let rows = try connection.query(
                "SELECT \(idColumn), TIME FROM \(table) ORDER BY TIME \(order), \(idColumn) \(order)"
            )
            guard rows.indices.contains(sourceIndex), rows.indices.contains(destinationIndex) else {
                throw DatabaseError.invalidRecord("reorder index is outside the current collection")
            }

            var reordered = rows
            let moved = reordered.remove(at: sourceIndex)
            reordered.insert(moved, at: destinationIndex)
            let originalTimes = rows.compactMap { $0["TIME"].int64 }
            guard originalTimes.count == rows.count else {
                throw DatabaseError.invalidRecord("ordered row is missing its time value")
            }
            let hasDuplicateTimes = Set(originalTimes).count != originalTimes.count
            for (index, row) in reordered.enumerated() {
                guard let id = row[idColumn].int64 else { continue }
                let time: Int64
                if hasDuplicateTimes {
                    // Android uses TIME as the ordering key. Normalize tied imported timestamps so
                    // a drag operation remains deterministic after the next launch.
                    time = ascending ? Int64(index) : Int64(reordered.count - index)
                } else {
                    time = originalTimes[index]
                }
                try connection.execute(
                    "UPDATE \(table) SET TIME = ? WHERE \(idColumn) = ?",
                    bindings: [.integer(time), .integer(id)]
                )
            }
        }
    }
}
