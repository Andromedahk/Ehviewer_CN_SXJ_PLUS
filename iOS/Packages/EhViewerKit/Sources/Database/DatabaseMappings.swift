import Domain

enum DatabaseMappings {
    static let galleryColumns = """
        GID, TOKEN, TITLE, TITLE_JPN, THUMB, CATEGORY, POSTED, UPLOADER, RATING,
        SIMPLE_LANGUAGE
        """

    static func galleryValues(_ gallery: Gallery) throws -> [SQLiteValue] {
        guard gallery.gid >= 0 else {
            throw DatabaseError.invalidRecord("gallery gid must be non-negative")
        }
        return [
            .integer(gallery.gid),
            gallery.token.sqliteValue,
            gallery.title.sqliteValue,
            gallery.titleJpn.sqliteValue,
            gallery.thumb.sqliteValue,
            .integer(Int64(gallery.category)),
            gallery.posted.sqliteValue,
            gallery.uploader.sqliteValue,
            .real(gallery.rating),
            gallery.simpleLanguage.sqliteValue
        ]
    }

    static func gallery(from row: SQLiteRow) -> Gallery {
        var gallery = Gallery(gid: row["GID"].int64 ?? -1)
        gallery.token = row["TOKEN"].string
        gallery.title = row["TITLE"].string
        gallery.titleJpn = row["TITLE_JPN"].string
        gallery.thumb = row["THUMB"].string
        gallery.category = Int(row["CATEGORY"].int64 ?? 0)
        gallery.posted = row["POSTED"].string
        gallery.uploader = row["UPLOADER"].string
        gallery.rating = row["RATING"].double ?? 0
        gallery.simpleLanguage = row["SIMPLE_LANGUAGE"].string
        return gallery
    }

    static func bool(_ value: SQLiteValue, default defaultValue: Bool = false) -> Bool {
        value.int64.map { $0 != 0 } ?? defaultValue
    }

    static func escapedLikePattern(_ input: String) -> String {
        let escaped = input
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }
}
