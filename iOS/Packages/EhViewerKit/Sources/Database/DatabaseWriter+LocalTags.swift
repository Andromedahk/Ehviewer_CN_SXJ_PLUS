import Domain
import Foundation

public extension DatabaseWriter {
    func replaceLocalTags(gid: Int64, tags values: [String], updatedAt: Int64) throws {
        guard gid >= 0 else { throw DatabaseError.invalidRecord("local-tag gid must be non-negative") }
        let tags = LocalGalleryTag.normalized(values)
        let serialized = try Self.encodeTagList(tags.map(\.qualified))

        try connection.transaction {
            try connection.execute("DELETE FROM LOCAL_TAG WHERE GID = ?", bindings: [.integer(gid)])
            try connection.execute(
                "DELETE FROM LOCAL_TAG_SEARCH WHERE GID = ?",
                bindings: [.integer(gid)]
            )
            for tag in tags {
                try connection.execute(
                    """
                    INSERT OR IGNORE INTO LOCAL_TAG (GID, QUALIFIED, NAMESPACE, VALUE)
                    VALUES (?, ?, ?, ?)
                    """,
                    bindings: [
                        .integer(gid),
                        .text(tag.qualified),
                        .text(tag.namespace),
                        .text(tag.name)
                    ]
                )
            }
            if !tags.isEmpty {
                try connection.execute(
                    "INSERT INTO LOCAL_TAG_SEARCH (GID, SEARCH_TEXT) VALUES (?, ?)",
                    bindings: [.integer(gid), .text(tags.map(\.qualified).joined(separator: "\n"))]
                )
            }
            try connection.execute(
                "UPDATE DOWNLOADS SET SIMPLE_TAGS = ? WHERE GID = ?",
                bindings: [.text(serialized), .integer(gid)]
            )
            var legacy = Self.makeLegacyTags(gid: gid, tags: tags)
            legacy.updatedAt = updatedAt
            legacy.createdAt = updatedAt
            try upsertGalleryTags(legacy)
        }
    }

    func removeLocalTags(gid: Int64) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM LOCAL_TAG WHERE GID = ?", bindings: [.integer(gid)])
            try connection.execute(
                "DELETE FROM LOCAL_TAG_SEARCH WHERE GID = ?",
                bindings: [.integer(gid)]
            )
        }
    }

    func localTags(gid: Int64) throws -> [String] {
        try connection.query(
            "SELECT QUALIFIED FROM LOCAL_TAG WHERE GID = ? ORDER BY QUALIFIED ASC",
            bindings: [.integer(gid)]
        ).compactMap { $0["QUALIFIED"].string }
    }

    func hasLocalTags(gid: Int64) throws -> Bool {
        try connection.scalarInt(
            "SELECT 1 FROM LOCAL_TAG_SEARCH WHERE GID = ? LIMIT 1",
            bindings: [.integer(gid)]
        ) != nil
    }

    func searchLocalTags(_ query: String) throws -> Set<Int64> {
        let terms = LocalGalleryTag.searchTerms(in: query)
        guard !terms.isEmpty else { return [] }
        let predicates = Array(repeating: "instr(SEARCH_TEXT, ?) > 0", count: terms.count)
            .joined(separator: " AND ")
        return Set(try connection.query(
            "SELECT GID FROM LOCAL_TAG_SEARCH WHERE \(predicates) ORDER BY GID ASC",
            bindings: terms.map(SQLiteValue.text)
        ).compactMap { $0["GID"].int64 })
    }

    /// Rehydrates a missing index from downloaded JSON tags and Android-compatible Gallery_Tags.
    func rebuildLocalTagIndex() throws {
        let downloads = try self.downloads()
        for download in downloads where !(try hasLocalTags(gid: download.gid)) {
            let tags = LocalGalleryTag.normalized(download.simpleTags ?? [])
            if !tags.isEmpty {
                try replaceLocalTags(
                    gid: download.gid,
                    tags: tags.map(\.qualified),
                    updatedAt: download.time
                )
            }
        }
        for record in try allGalleryTags() where !(try hasLocalTags(gid: record.gid)) {
            let tags = Self.tags(from: record)
            if !tags.isEmpty {
                try replaceLocalTags(
                    gid: record.gid,
                    tags: tags,
                    updatedAt: record.updatedAt ?? record.createdAt ?? 0
                )
            }
        }
    }

    func localTagUpdateSnapshot() throws -> LocalTagUpdateSnapshot? {
        try connection.query(
            "SELECT * FROM LOCAL_TAG_UPDATE_TASK WHERE ID = 1 LIMIT 1"
        ).first.flatMap(Self.makeLocalTagUpdateSnapshot)
    }

    func createLocalTagUpdate(
        mode: LocalTagUpdateMode,
        downloads: [DownloadInfo]
    ) throws -> LocalTagUpdateSnapshot {
        let selected = try downloads.filter { download in
            guard download.gid > 0 else { return false }
            if mode == .all { return true }
            return try !hasLocalTags(gid: download.gid)
        }
        let now = Self.nowMilliseconds()
        try connection.transaction {
            try connection.execute("DELETE FROM LOCAL_TAG_UPDATE_ITEM")
            try connection.execute("DELETE FROM LOCAL_TAG_UPDATE_TASK")
            try connection.execute(
                """
                INSERT INTO LOCAL_TAG_UPDATE_TASK (
                    ID, MODE, STATE, TOTAL, COMPLETED, STATUS_TAGGED, NEXT_POSITION,
                    CURRENT_GID, ERROR, UPDATED_AT
                ) VALUES (1, ?, ?, ?, 0, 0, 0, NULL, NULL, ?)
                """,
                bindings: [
                    .integer(Int64(mode.rawValue)),
                    .integer(Int64(LocalTagUpdateState.paused.rawValue)),
                    .integer(Int64(selected.count)),
                    .integer(now)
                ]
            )
            for (position, download) in selected.enumerated() {
                try connection.execute(
                    "INSERT INTO LOCAL_TAG_UPDATE_ITEM (POSITION, GID, TOKEN) VALUES (?, ?, ?)",
                    bindings: [
                        .integer(Int64(position)),
                        .integer(download.gid),
                        download.token.sqliteValue
                    ]
                )
            }
        }
        return LocalTagUpdateSnapshot(
            mode: mode,
            state: .paused,
            total: selected.count,
            updatedAt: now
        )
    }

    func nextLocalTagUpdateItems(limit: Int) throws -> [LocalTagUpdateItem] {
        guard limit > 0, let task = try connection.query(
            "SELECT NEXT_POSITION FROM LOCAL_TAG_UPDATE_TASK WHERE ID = 1 LIMIT 1"
        ).first else { return [] }
        let nextPosition = task["NEXT_POSITION"].int64 ?? 0
        return try connection.query(
            """
            SELECT POSITION, GID, TOKEN FROM LOCAL_TAG_UPDATE_ITEM
            WHERE POSITION >= ? ORDER BY POSITION ASC LIMIT ?
            """,
            bindings: [.integer(nextPosition), .integer(Int64(limit))]
        ).map {
            LocalTagUpdateItem(
                position: Int($0["POSITION"].int64 ?? 0),
                gid: $0["GID"].int64 ?? -1,
                token: $0["TOKEN"].string
            )
        }
    }

    func setLocalTagUpdateState(
        _ state: LocalTagUpdateState,
        errorMessage: String?
    ) throws {
        try connection.execute(
            """
            UPDATE LOCAL_TAG_UPDATE_TASK SET STATE = ?, ERROR = ?, UPDATED_AT = ? WHERE ID = 1
            """,
            bindings: [
                .integer(Int64(state.rawValue)),
                errorMessage.sqliteValue,
                .integer(Self.nowMilliseconds())
            ]
        )
    }

    func setLocalTagUpdateCurrentGID(_ gid: Int64?) throws {
        try connection.execute(
            "UPDATE LOCAL_TAG_UPDATE_TASK SET CURRENT_GID = ?, UPDATED_AT = ? WHERE ID = 1",
            bindings: [gid.sqliteValue, .integer(Self.nowMilliseconds())]
        )
    }

    func completeLocalTagUpdateItem(
        _ item: LocalTagUpdateItem,
        statusTagged: Bool
    ) throws {
        try connection.execute(
            """
            UPDATE LOCAL_TAG_UPDATE_TASK SET
                COMPLETED = COMPLETED + 1,
                STATUS_TAGGED = STATUS_TAGGED + ?,
                NEXT_POSITION = ?,
                CURRENT_GID = NULL,
                ERROR = NULL,
                UPDATED_AT = ?
            WHERE ID = 1
            """,
            bindings: [
                .integer(statusTagged ? 1 : 0),
                .integer(Int64(item.position + 1)),
                .integer(Self.nowMilliseconds())
            ]
        )
    }

    private static func makeLocalTagUpdateSnapshot(_ row: SQLiteRow) -> LocalTagUpdateSnapshot? {
        guard let modeRaw = row["MODE"].int64,
              let stateRaw = row["STATE"].int64,
              let mode = LocalTagUpdateMode(rawValue: Int(modeRaw)),
              let state = LocalTagUpdateState(rawValue: Int(stateRaw)) else { return nil }
        return LocalTagUpdateSnapshot(
            mode: mode,
            state: state,
            total: Int(row["TOTAL"].int64 ?? 0),
            completed: Int(row["COMPLETED"].int64 ?? 0),
            statusTagged: Int(row["STATUS_TAGGED"].int64 ?? 0),
            currentGID: row["CURRENT_GID"].int64,
            errorMessage: row["ERROR"].string,
            updatedAt: row["UPDATED_AT"].int64 ?? 0
        )
    }

    private static func encodeTagList(_ tags: [String]) throws -> String {
        let data = try JSONEncoder().encode(tags)
        guard let value = String(data: data, encoding: .utf8) else {
            throw DatabaseError.invalidRecord("local tags are not valid UTF-8")
        }
        return value
    }

    private static func makeLegacyTags(
        gid: Int64,
        tags: [LocalGalleryTag]
    ) -> GalleryTagsRecord {
        let grouped = Dictionary(grouping: tags) { $0.namespace.isEmpty ? "rows" : $0.namespace }
        func csv(_ namespace: String) -> String? {
            let values = grouped[namespace]?.map(\.name) ?? []
            return values.isEmpty ? nil : values.joined(separator: ",")
        }
        var result = GalleryTagsRecord(gid: gid)
        result.rows = csv("rows")
        result.artist = csv("artist")
        result.cosplayer = csv("cosplayer")
        result.character = csv("character")
        result.female = csv("female")
        result.group = csv("group")
        result.language = csv("language")
        result.male = csv("male")
        result.misc = csv("misc")
        result.mixed = csv("mixed")
        result.other = csv("other")
        result.parody = csv("parody")
        result.reclass = csv("reclass")
        return result
    }

    private static func tags(from record: GalleryTagsRecord) -> [String] {
        let values: [(String, String?)] = [
            ("rows", record.rows), ("artist", record.artist), ("cosplayer", record.cosplayer),
            ("character", record.character), ("female", record.female), ("group", record.group),
            ("language", record.language), ("male", record.male), ("misc", record.misc),
            ("mixed", record.mixed), ("other", record.other), ("parody", record.parody),
            ("reclass", record.reclass)
        ]
        return values.flatMap { namespace, csv in
            (csv ?? "").split(separator: ",").map { rawValue in
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return namespace == "rows" || value.contains(":") ? value : "\(namespace):\(value)"
            }
        }
    }

    private static func nowMilliseconds() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}
