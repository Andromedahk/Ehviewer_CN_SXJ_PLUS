public struct DownloadLabelRecord: Codable, Equatable, Hashable, Sendable {
    public var id: Int64?
    public var label: String
    /// Ordering key, retained as epoch milliseconds for Android database compatibility.
    public var time: Int64

    public init(id: Int64? = nil, label: String, time: Int64) {
        self.id = id
        self.label = label
        self.time = time
    }
}

public struct DownloadDirectoryBinding: Codable, Equatable, Hashable, Sendable {
    public static let localStorageType = "local"
    public static let smbStorageType = "smb"

    public var gid: Int64
    public var directoryName: String?
    public var storageType: String
    public var storageProfileID: String?

    public init(
        gid: Int64,
        directoryName: String? = nil,
        storageType: String = Self.localStorageType,
        storageProfileID: String? = nil
    ) {
        self.gid = gid
        self.directoryName = directoryName
        self.storageType = storageType
        self.storageProfileID = storageProfileID
    }
}

public struct GalleryTagsRecord: Codable, Equatable, Hashable, Sendable {
    public var gid: Int64
    public var rows: String? = nil
    public var artist: String? = nil
    public var cosplayer: String? = nil
    public var character: String? = nil
    public var female: String? = nil
    public var group: String? = nil
    public var language: String? = nil
    public var male: String? = nil
    public var misc: String? = nil
    public var mixed: String? = nil
    public var other: String? = nil
    public var parody: String? = nil
    public var reclass: String? = nil
    public var createdAt: Int64? = nil
    public var updatedAt: Int64? = nil

    public init(gid: Int64) {
        self.gid = gid
    }
}

public struct HistoryRecord: Codable, Equatable, Hashable, Sendable {
    public var gallery: Gallery
    public var mode: Int
    public var time: Int64

    public init(gallery: Gallery, mode: Int = 0, time: Int64) {
        self.gallery = gallery
        self.mode = mode
        self.time = time
    }

    public var gid: Int64 { gallery.gid }
}

public struct SavedSearchRecord: Codable, Equatable, Hashable, Sendable {
    public var id: Int64?
    public var name: String?
    public var mode: Int
    public var category: Int
    public var keyword: String?
    public var advancedSearch: Int
    public var minimumRating: Int
    public var pageFrom: Int
    public var pageTo: Int
    public var time: Int64

    public init(
        id: Int64? = nil,
        name: String? = nil,
        mode: Int = 0,
        category: Int = 0,
        keyword: String? = nil,
        advancedSearch: Int = 0,
        minimumRating: Int = 0,
        pageFrom: Int = -1,
        pageTo: Int = -1,
        time: Int64
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.category = category
        self.keyword = keyword
        self.advancedSearch = advancedSearch
        self.minimumRating = minimumRating
        self.pageFrom = pageFrom
        self.pageTo = pageTo
        self.time = time
    }
}

public struct LocalFavoriteRecord: Codable, Equatable, Hashable, Sendable {
    public var gallery: Gallery
    public var time: Int64

    public init(gallery: Gallery, time: Int64) {
        self.gallery = gallery
        self.time = time
    }

    public var gid: Int64 { gallery.gid }
}

public struct BookmarkRecord: Codable, Equatable, Hashable, Sendable {
    public var gallery: Gallery
    /// Zero-based page index, matching the Android BOOKMARKS table.
    public var page: Int
    public var time: Int64

    public init(gallery: Gallery, page: Int, time: Int64) {
        self.gallery = gallery
        self.page = page
        self.time = time
    }

    public var gid: Int64 { gallery.gid }
}

public struct FilterRuleRecord: Codable, Equatable, Hashable, Sendable {
    public var id: Int64?
    public var mode: Int
    public var text: String?
    public var isEnabled: Bool

    public init(id: Int64? = nil, mode: Int, text: String?, isEnabled: Bool = true) {
        self.id = id
        self.mode = mode
        self.text = text
        self.isEnabled = isEnabled
    }
}

public struct BlacklistRecord: Codable, Equatable, Hashable, Sendable {
    public var id: Int64?
    public var username: String
    public var reason: String?
    public var angryWith: String?
    public var addedAt: String?
    public var mode: Int?

    public init(
        id: Int64? = nil,
        username: String,
        reason: String? = nil,
        angryWith: String? = nil,
        addedAt: String? = nil,
        mode: Int? = nil
    ) {
        self.id = id
        self.username = username
        self.reason = reason
        self.angryWith = angryWith
        self.addedAt = addedAt
        self.mode = mode
    }
}

// Source-compatible names used in the Android implementation and migration notes.
public typealias DownloadLabel = DownloadLabelRecord
public typealias DownloadDirname = DownloadDirectoryBinding
public typealias GalleryTags = GalleryTagsRecord
public typealias HistoryInfo = HistoryRecord
public typealias QuickSearch = SavedSearchRecord
public typealias LocalFavoriteInfo = LocalFavoriteRecord
public typealias BookmarkInfo = BookmarkRecord
public typealias Filter = FilterRuleRecord
public typealias BlackList = BlacklistRecord
