import Foundation

/// The ten gallery categories understood by E-Hentai's `f_cats` bit mask.
public enum GalleryCategory: Int, CaseIterable, Codable, Hashable, Sendable {
    case misc = 0x001
    case doujinshi = 0x002
    case manga = 0x004
    case artistCG = 0x008
    case gameCG = 0x010
    case imageSet = 0x020
    case cosplay = 0x040
    case asianPorn = 0x080
    case nonH = 0x100
    case western = 0x200

    public static let allMask = 0x3ff
}

public enum GalleryTopListRange: String, CaseIterable, Codable, Hashable, Sendable {
    case allTime = "11"
    case pastYear = "12"
    case pastMonth = "13"
    case yesterday = "15"
}

/// A gallery-list origin. Uploader, tag and keyword variants are also used by Top Lists links.
public enum GalleryListSource: Codable, Equatable, Hashable, Sendable {
    case home
    case subscriptions
    case popular
    case topList(GalleryTopListRange)
    case uploader(String)
    case tag(String)
    case search(String)
    case imageSearch

    public var supportsCategoryFilter: Bool {
        switch self {
        case .home, .subscriptions, .search:
            true
        case .popular, .topList, .uploader, .tag, .imageSearch:
            false
        }
    }
}

public struct GalleryListQuery: Codable, Equatable, Hashable, Sendable {
    public var source: GalleryListSource
    /// Categories included in the result, expressed with Android-compatible bits.
    public var includedCategoryMask: Int
    /// Optional keyword for the subscriptions endpoint, which does not carry the keyword in its source enum.
    public var searchKeyword: String?
    /// Optional Android advanced-search parameters.
    public var searchOptions: GallerySearchOptions?

    public init(
        source: GalleryListSource,
        includedCategoryMask: Int = GalleryCategory.allMask,
        searchKeyword: String? = nil,
        searchOptions: GallerySearchOptions? = nil
    ) {
        self.source = source
        self.includedCategoryMask = includedCategoryMask & GalleryCategory.allMask
        self.searchKeyword = searchKeyword
        self.searchOptions = searchOptions
    }

    public var selectedCategories: Set<GalleryCategory> {
        Set(GalleryCategory.allCases.filter { includedCategoryMask & $0.rawValue != 0 })
    }
}

public struct GalleryCalendarDate: Codable, Equatable, Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }
}

public enum GalleryRelativeDateJump: String, CaseIterable, Codable, Hashable, Sendable {
    case oneDay = "1d"
    case threeDays = "3d"
    case oneWeek = "1w"
    case twoWeeks = "2w"
    case oneMonth = "1m"
    case sixMonths = "6m"
    case oneYear = "1y"
    case twoYears = "2y"
}

public enum GalleryDateJump: Codable, Equatable, Hashable, Sendable {
    case date(GalleryCalendarDate)
    case relative(GalleryRelativeDateJump)
}

/// The server supports either numbered pages or opaque before/after cursor links.
public enum GalleryListPage: Codable, Equatable, Hashable, Sendable {
    case initial
    case number(Int)
    case cursor(String)
    case dateJump(baseCursor: String, target: GalleryDateJump)
}

/// The minimum state needed to restore a search list without replaying its first request.
/// Image bytes are deliberately excluded; restored image searches continue from server cursors.
public struct GalleryListSnapshot: Codable, Equatable, Sendable {
    public var query: GalleryListQuery
    public var galleries: [Gallery]
    public var pageResult: GalleryListResult?
    public var currentPage: Int

    public init(
        query: GalleryListQuery,
        galleries: [Gallery],
        pageResult: GalleryListResult?,
        currentPage: Int
    ) {
        self.query = query
        self.galleries = galleries
        self.pageResult = pageResult
        self.currentPage = max(0, currentPage)
    }
}

public protocol GalleryListRepository: Sendable {
    func fetchGalleries(
        query: GalleryListQuery,
        page: GalleryListPage,
        forceRefresh: Bool
    ) async throws -> GalleryListResult

    func searchGalleriesByImage(
        _ request: GalleryImageSearchRequest
    ) async throws -> GalleryListResult

    func fetchTopLists(forceRefresh: Bool) async throws -> TopListDetail
}

/// Loads the complete gallery page independently from list pagination and presentation state.
public protocol GalleryDetailRepository: Sendable {
    func fetchGalleryDetail(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> GalleryDetail

    func rateGallery(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        rating: Double
    ) async throws -> GalleryRating
}

/// Authenticated mutations and secondary gallery resources are kept behind one boundary so every
/// caller uses the same Android-compatible fields, referer policy and error mapping.
public protocol GalleryServerInteractionRepository: Sendable {
    func fetchFavoriteCategories(forceRefresh: Bool) async throws -> [FavoriteCategorySummary]
    func setFavorite(gid: Int64, token: String, category: Int?, note: String?) async throws

    func fetchComments(
        gid: Int64,
        token: String,
        allComments: Bool,
        forceRefresh: Bool
    ) async throws -> CommentList
    func fetchEditableComment(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        commentID: Int64
    ) async throws -> EditableComment
    func submitComment(
        gid: Int64,
        token: String,
        comment: String,
        commentID: Int64?
    ) async throws -> CommentList
    func voteComment(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        commentID: Int64,
        vote: Int
    ) async throws -> CommentVote

    func fetchMyTags(forceRefresh: Bool) async throws -> UserTagList
    func addMyTag(
        name: String,
        watched: Bool,
        hidden: Bool,
        color: String?,
        weight: Int
    ) async throws -> UserTagList
    func deleteMyTag(_ tag: UserTag) async throws -> UserTagList

    func fetchTorrents(gid: Int64, token: String, forceRefresh: Bool) async throws -> [TorrentInfo]
    func fetchArchiveOptions(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> ArchiveResult
    func fetchArchiver(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> ArchiverData
    func requestHAtHArchive(
        gid: Int64,
        token: String,
        parameterOr: String,
        resolution: String
    ) async throws
    func prepareArchiverDownload(
        gid: Int64,
        token: String,
        actionURL: String,
        type: ArchiverDownloadType
    ) async throws -> String
}
