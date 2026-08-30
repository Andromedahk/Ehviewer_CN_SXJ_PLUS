import Domain
import Foundation

public extension DatabaseWriter {
    // MARK: Saved / quick searches

    func savedSearches() throws -> [SavedSearchRecord] {
        try connection.query(
            """
            SELECT _id, NAME, MODE, CATEGORY, KEYWORD, ADVANCE_SEARCH, MIN_RATING,
                   PAGE_FROM, PAGE_TO, TIME
            FROM QUICK_SEARCH ORDER BY TIME ASC, _id ASC
            """
        ).map(Self.makeSavedSearch)
    }

    func savedSearch(id: Int64) throws -> SavedSearchRecord? {
        try connection.query(
            """
            SELECT _id, NAME, MODE, CATEGORY, KEYWORD, ADVANCE_SEARCH, MIN_RATING,
                   PAGE_FROM, PAGE_TO, TIME
            FROM QUICK_SEARCH WHERE _id = ? LIMIT 1
            """,
            bindings: [.integer(id)]
        ).first.map(Self.makeSavedSearch)
    }

    @discardableResult
    func upsertSavedSearch(_ search: SavedSearchRecord) throws -> SavedSearchRecord {
        let normalizedName = search.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedName, normalizedName.isEmpty {
            throw DatabaseError.invalidRecord("saved-search name cannot be empty")
        }
        if let normalizedName {
            var duplicateSQL = "SELECT COUNT(*) FROM QUICK_SEARCH WHERE NAME = ? COLLATE NOCASE"
            var duplicateBindings: [SQLiteValue] = [.text(normalizedName)]
            if let id = search.id {
                duplicateSQL += " AND _id <> ?"
                duplicateBindings.append(.integer(id))
            }
            guard try connection.scalarInt(duplicateSQL, bindings: duplicateBindings) == 0 else {
                throw DatabaseError.duplicateValue(field: "saved-search name")
            }
        }

        let commonBindings: [SQLiteValue] = [
            normalizedName.sqliteValue,
            .integer(Int64(search.mode)),
            .integer(Int64(search.category)),
            search.keyword.sqliteValue,
            .integer(Int64(search.advancedSearch)),
            .integer(Int64(search.minimumRating)),
            .integer(Int64(search.pageFrom)),
            .integer(Int64(search.pageTo)),
            .integer(search.time)
        ]

        let id: Int64
        if let existingID = search.id {
            try connection.execute(
                """
                INSERT INTO QUICK_SEARCH (
                    _id, NAME, MODE, CATEGORY, KEYWORD, ADVANCE_SEARCH, MIN_RATING,
                    PAGE_FROM, PAGE_TO, TIME
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(_id) DO UPDATE SET
                    NAME = excluded.NAME,
                    MODE = excluded.MODE,
                    CATEGORY = excluded.CATEGORY,
                    KEYWORD = excluded.KEYWORD,
                    ADVANCE_SEARCH = excluded.ADVANCE_SEARCH,
                    MIN_RATING = excluded.MIN_RATING,
                    PAGE_FROM = excluded.PAGE_FROM,
                    PAGE_TO = excluded.PAGE_TO,
                    TIME = excluded.TIME
                """,
                bindings: [.integer(existingID)] + commonBindings
            )
            id = existingID
        } else {
            try connection.execute(
                """
                INSERT INTO QUICK_SEARCH (
                    NAME, MODE, CATEGORY, KEYWORD, ADVANCE_SEARCH, MIN_RATING,
                    PAGE_FROM, PAGE_TO, TIME
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                bindings: commonBindings
            )
            id = connection.lastInsertedRowID()
        }

        var persisted = search
        persisted.id = id
        persisted.name = normalizedName
        return persisted
    }

    @discardableResult
    func deleteSavedSearch(id: Int64) throws -> Bool {
        try connection.execute("DELETE FROM QUICK_SEARCH WHERE _id = ?", bindings: [.integer(id)])
        return connection.changes() > 0
    }

    func moveSavedSearch(from sourceIndex: Int, to destinationIndex: Int) throws {
        try reorderRows(
            table: "QUICK_SEARCH",
            idColumn: "_id",
            ascending: true,
            from: sourceIndex,
            to: destinationIndex
        )
    }

    // MARK: Filters

    func filterRules(enabledOnly: Bool = false) throws -> [FilterRuleRecord] {
        let whereClause = enabledOnly ? " WHERE COALESCE(ENABLE, 1) <> 0" : ""
        return try connection.query(
            "SELECT _id, MODE, TEXT, ENABLE FROM FILTER\(whereClause) ORDER BY _id ASC"
        ).map(Self.makeFilterRule)
    }

    @discardableResult
    func upsertFilterRule(_ rule: FilterRuleRecord) throws -> FilterRuleRecord {
        let id: Int64
        if let existingID = rule.id {
            try connection.execute(
                """
                INSERT INTO FILTER (_id, MODE, TEXT, ENABLE) VALUES (?, ?, ?, ?)
                ON CONFLICT(_id) DO UPDATE SET
                    MODE = excluded.MODE,
                    TEXT = excluded.TEXT,
                    ENABLE = excluded.ENABLE
                """,
                bindings: [
                    .integer(existingID),
                    .integer(Int64(rule.mode)),
                    rule.text.sqliteValue,
                    .integer(rule.isEnabled ? 1 : 0)
                ]
            )
            id = existingID
        } else {
            try connection.execute(
                "INSERT INTO FILTER (MODE, TEXT, ENABLE) VALUES (?, ?, ?)",
                bindings: [
                    .integer(Int64(rule.mode)),
                    rule.text.sqliteValue,
                    .integer(rule.isEnabled ? 1 : 0)
                ]
            )
            id = connection.lastInsertedRowID()
        }
        var persisted = rule
        persisted.id = id
        return persisted
    }

    @discardableResult
    func setFilterRule(id: Int64, isEnabled: Bool) throws -> Bool {
        try connection.execute(
            "UPDATE FILTER SET ENABLE = ? WHERE _id = ?",
            bindings: [.integer(isEnabled ? 1 : 0), .integer(id)]
        )
        return connection.changes() > 0
    }

    @discardableResult
    func deleteFilterRule(id: Int64) throws -> Bool {
        try connection.execute("DELETE FROM FILTER WHERE _id = ?", bindings: [.integer(id)])
        return connection.changes() > 0
    }

    // MARK: Comment-user blacklist

    func blacklist() throws -> [BlacklistRecord] {
        try connection.query(
            """
            SELECT _id, BADGAYNAME, REASON, ANGRYWITH, ADD_TIME, MODE
            FROM Black_List ORDER BY ADD_TIME ASC, _id ASC
            """
        ).compactMap(Self.makeBlacklistRecord)
    }

    func isBlacklisted(username: String) throws -> Bool {
        try connection.scalarInt(
            "SELECT COUNT(*) FROM Black_List WHERE BADGAYNAME = ?",
            bindings: [.text(username)]
        ).map { $0 > 0 } ?? false
    }

    @discardableResult
    func upsertBlacklistRecord(_ record: BlacklistRecord) throws -> BlacklistRecord {
        let username = record.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            throw DatabaseError.invalidRecord("blacklist username cannot be empty")
        }
        var duplicateSQL = "SELECT COUNT(*) FROM Black_List WHERE BADGAYNAME = ?"
        var duplicateBindings: [SQLiteValue] = [.text(username)]
        if let id = record.id {
            duplicateSQL += " AND _id <> ?"
            duplicateBindings.append(.integer(id))
        }
        guard try connection.scalarInt(duplicateSQL, bindings: duplicateBindings) == 0 else {
            throw DatabaseError.duplicateValue(field: "blacklist username")
        }

        let values: [SQLiteValue] = [
            .text(username),
            record.reason.sqliteValue,
            record.angryWith.sqliteValue,
            record.addedAt.sqliteValue,
            record.mode.map { .integer(Int64($0)) } ?? .null
        ]
        let id: Int64
        if let existingID = record.id {
            try connection.execute(
                """
                INSERT INTO Black_List (_id, BADGAYNAME, REASON, ANGRYWITH, ADD_TIME, MODE)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(_id) DO UPDATE SET
                    BADGAYNAME = excluded.BADGAYNAME,
                    REASON = excluded.REASON,
                    ANGRYWITH = excluded.ANGRYWITH,
                    ADD_TIME = excluded.ADD_TIME,
                    MODE = excluded.MODE
                """,
                bindings: [.integer(existingID)] + values
            )
            id = existingID
        } else {
            try connection.execute(
                """
                INSERT INTO Black_List (BADGAYNAME, REASON, ANGRYWITH, ADD_TIME, MODE)
                VALUES (?, ?, ?, ?, ?)
                """,
                bindings: values
            )
            id = connection.lastInsertedRowID()
        }
        var persisted = record
        persisted.id = id
        persisted.username = username
        return persisted
    }

    @discardableResult
    func deleteBlacklistRecord(id: Int64) throws -> Bool {
        try connection.execute("DELETE FROM Black_List WHERE _id = ?", bindings: [.integer(id)])
        return connection.changes() > 0
    }

    private static func makeSavedSearch(_ row: SQLiteRow) -> SavedSearchRecord {
        SavedSearchRecord(
            id: row["_id"].int64,
            name: row["NAME"].string,
            mode: Int(row["MODE"].int64 ?? 0),
            category: Int(row["CATEGORY"].int64 ?? 0),
            keyword: row["KEYWORD"].string,
            advancedSearch: Int(row["ADVANCE_SEARCH"].int64 ?? 0),
            minimumRating: Int(row["MIN_RATING"].int64 ?? 0),
            pageFrom: Int(row["PAGE_FROM"].int64 ?? -1),
            pageTo: Int(row["PAGE_TO"].int64 ?? -1),
            time: row["TIME"].int64 ?? 0
        )
    }

    private static func makeFilterRule(_ row: SQLiteRow) -> FilterRuleRecord {
        FilterRuleRecord(
            id: row["_id"].int64,
            mode: Int(row["MODE"].int64 ?? 0),
            text: row["TEXT"].string,
            isEnabled: DatabaseMappings.bool(row["ENABLE"], default: true)
        )
    }

    private static func makeBlacklistRecord(_ row: SQLiteRow) -> BlacklistRecord? {
        guard let username = row["BADGAYNAME"].string else { return nil }
        return BlacklistRecord(
            id: row["_id"].int64,
            username: username,
            reason: row["REASON"].string,
            angryWith: row["ANGRYWITH"].string,
            addedAt: row["ADD_TIME"].string,
            mode: row["MODE"].int64.map(Int.init)
        )
    }
}
