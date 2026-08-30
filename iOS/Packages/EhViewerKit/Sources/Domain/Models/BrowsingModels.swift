public struct GalleryListResult: Codable, Equatable, Sendable {
    public var pages: Int
    public var nextPage: Int
    public var resultCount: String?
    public var firstHref: String?
    public var previousHref: String?
    public var nextHref: String?
    public var lastHref: String?
    public var customError: String?
    public var hasNoWatchedTags: Bool
    public var galleries: [Gallery]

    public init(
        pages: Int = 0,
        nextPage: Int = 0,
        resultCount: String? = nil,
        firstHref: String? = nil,
        previousHref: String? = nil,
        nextHref: String? = nil,
        lastHref: String? = nil,
        customError: String? = nil,
        hasNoWatchedTags: Bool = false,
        galleries: [Gallery] = []
    ) {
        self.pages = pages
        self.nextPage = nextPage
        self.resultCount = resultCount
        self.firstHref = firstHref
        self.previousHref = previousHref
        self.nextHref = nextHref
        self.lastHref = lastHref
        self.customError = customError
        self.hasNoWatchedTags = hasNoWatchedTags
        self.galleries = galleries
    }
}

public struct FavoriteCategorySummary: Codable, Equatable, Sendable {
    public let slot: Int
    public let name: String
    public let count: Int

    public init(slot: Int, name: String, count: Int) {
        self.slot = slot
        self.name = name
        self.count = count
    }
}

public struct FavoritesResult: Codable, Equatable, Sendable {
    public let categories: [FavoriteCategorySummary]
    public let order: String?
    public let list: GalleryListResult

    public init(
        categories: [FavoriteCategorySummary],
        order: String?,
        list: GalleryListResult
    ) {
        self.categories = categories
        self.order = order
        self.list = list
    }
}

public struct HomeDetail: Codable, Equatable, Sendable {
    public var used: Int64
    public var total: Int64
    public var resetCost: Int64
    public var fromGalleryVisits: Int64
    public var fromTorrentCompletions: Int64
    public var fromArchiveDownloads: Int64
    public var fromHentaiAtHome: Int64
    public var currentModerationPower: Int64

    public init(
        used: Int64 = 0,
        total: Int64 = 0,
        resetCost: Int64 = 0,
        fromGalleryVisits: Int64 = 0,
        fromTorrentCompletions: Int64 = 0,
        fromArchiveDownloads: Int64 = 0,
        fromHentaiAtHome: Int64 = 0,
        currentModerationPower: Int64 = 0
    ) {
        self.used = used
        self.total = total
        self.resetCost = resetCost
        self.fromGalleryVisits = fromGalleryVisits
        self.fromTorrentCompletions = fromTorrentCompletions
        self.fromArchiveDownloads = fromArchiveDownloads
        self.fromHentaiAtHome = fromHentaiAtHome
        self.currentModerationPower = currentModerationPower
    }
}

public enum TopListType: String, Codable, CaseIterable, Sendable {
    case gallery
    case uploader
    case tagging
    case hentaiAtHome
    case ehTracker
    case cleanup
    case ratingAndReviewing
}

public struct TopListItem: Codable, Equatable, Sendable {
    public let value: String
    public let href: String

    public init(value: String, href: String) {
        self.value = value
        self.href = href
    }
}

public struct TopListInfo: Codable, Equatable, Sendable {
    public let type: TopListType
    public let allTime: [TopListItem]
    public let pastYear: [TopListItem]
    public let pastMonth: [TopListItem]
    public let yesterday: [TopListItem]

    public init(
        type: TopListType,
        allTime: [TopListItem],
        pastYear: [TopListItem],
        pastMonth: [TopListItem],
        yesterday: [TopListItem]
    ) {
        self.type = type
        self.allTime = allTime
        self.pastYear = pastYear
        self.pastMonth = pastMonth
        self.yesterday = yesterday
    }
}

public struct TopListDetail: Codable, Equatable, Sendable {
    public let title: String
    public let lists: [TopListInfo]

    public init(title: String, lists: [TopListInfo]) {
        self.title = title
        self.lists = lists
    }

    public subscript(type: TopListType) -> TopListInfo? {
        lists.first { $0.type == type }
    }
}
