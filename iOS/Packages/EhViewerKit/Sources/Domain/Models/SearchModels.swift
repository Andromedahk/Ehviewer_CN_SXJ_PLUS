import Foundation

/// The four text-search modes exposed by the Android search panel.
public enum SearchScope: String, CaseIterable, Codable, Hashable, Sendable {
    case normal
    case subscriptions
    case uploader
    case tag

    public var title: String {
        switch self {
        case .normal: "普通搜索"
        case .subscriptions: "订阅搜索"
        case .uploader: "指定上传者"
        case .tag: "指定标签"
        }
    }

    public var prompt: String {
        switch self {
        case .normal: "搜索关键词"
        case .subscriptions: "在订阅中搜索"
        case .uploader: "输入上传者名称"
        case .tag: "输入标签名称"
        }
    }

    /// Android's ListUrlBuilder mode value, retained for quick-search migration.
    public var androidMode: Int {
        switch self {
        case .normal: 0
        case .subscriptions: 5
        case .uploader: 1
        case .tag: 2
        }
    }

    public init?(androidMode: Int) {
        switch androidMode {
        case 0: self = .normal
        case 5: self = .subscriptions
        case 1: self = .uploader
        case 2: self = .tag
        default: return nil
        }
    }
}

/// The bit flags used by Android's `AdvanceSearchTable`.
public struct SearchAdvancedOptions: Codable, Equatable, Hashable, Sendable {
    public static let searchGalleryTitleBit = 0x001
    public static let searchGalleryTagsBit = 0x002
    public static let searchGalleryDescriptionBit = 0x004
    public static let searchTorrentFilenamesBit = 0x008
    public static let onlyShowGalleriesWithTorrentsBit = 0x010
    public static let searchLowWeightTagsBit = 0x020
    public static let searchDownvotedTagsBit = 0x040
    public static let searchExpungedGalleriesBit = 0x080
    public static let disableDefaultFilterLanguageBit = 0x100
    public static let disableDefaultFilterUploaderBit = 0x200
    public static let disableDefaultFilterTagsBit = 0x400

    public var searchGalleryTitle: Bool
    public var searchGalleryTags: Bool
    public var searchGalleryDescription: Bool
    public var searchTorrentFilenames: Bool
    public var onlyShowGalleriesWithTorrents: Bool
    public var searchLowWeightTags: Bool
    public var searchDownvotedTags: Bool
    public var searchExpungedGalleries: Bool
    public var disableDefaultFilterLanguage: Bool
    public var disableDefaultFilterUploader: Bool
    public var disableDefaultFilterTags: Bool

    public init(
        searchGalleryTitle: Bool = true,
        searchGalleryTags: Bool = true,
        searchGalleryDescription: Bool = false,
        searchTorrentFilenames: Bool = false,
        onlyShowGalleriesWithTorrents: Bool = false,
        searchLowWeightTags: Bool = false,
        searchDownvotedTags: Bool = false,
        searchExpungedGalleries: Bool = false,
        disableDefaultFilterLanguage: Bool = false,
        disableDefaultFilterUploader: Bool = false,
        disableDefaultFilterTags: Bool = false
    ) {
        self.searchGalleryTitle = searchGalleryTitle
        self.searchGalleryTags = searchGalleryTags
        self.searchGalleryDescription = searchGalleryDescription
        self.searchTorrentFilenames = searchTorrentFilenames
        self.onlyShowGalleriesWithTorrents = onlyShowGalleriesWithTorrents
        self.searchLowWeightTags = searchLowWeightTags
        self.searchDownvotedTags = searchDownvotedTags
        self.searchExpungedGalleries = searchExpungedGalleries
        self.disableDefaultFilterLanguage = disableDefaultFilterLanguage
        self.disableDefaultFilterUploader = disableDefaultFilterUploader
        self.disableDefaultFilterTags = disableDefaultFilterTags
    }

    public init(rawValue: Int) {
        searchGalleryTitle = rawValue & Self.searchGalleryTitleBit != 0
        searchGalleryTags = rawValue & Self.searchGalleryTagsBit != 0
        searchGalleryDescription = rawValue & Self.searchGalleryDescriptionBit != 0
        searchTorrentFilenames = rawValue & Self.searchTorrentFilenamesBit != 0
        onlyShowGalleriesWithTorrents = rawValue & Self.onlyShowGalleriesWithTorrentsBit != 0
        searchLowWeightTags = rawValue & Self.searchLowWeightTagsBit != 0
        searchDownvotedTags = rawValue & Self.searchDownvotedTagsBit != 0
        searchExpungedGalleries = rawValue & Self.searchExpungedGalleriesBit != 0
        disableDefaultFilterLanguage = rawValue & Self.disableDefaultFilterLanguageBit != 0
        disableDefaultFilterUploader = rawValue & Self.disableDefaultFilterUploaderBit != 0
        disableDefaultFilterTags = rawValue & Self.disableDefaultFilterTagsBit != 0
    }

    public var rawValue: Int {
        var value = 0
        if searchGalleryTitle { value |= Self.searchGalleryTitleBit }
        if searchGalleryTags { value |= Self.searchGalleryTagsBit }
        if searchGalleryDescription { value |= Self.searchGalleryDescriptionBit }
        if searchTorrentFilenames { value |= Self.searchTorrentFilenamesBit }
        if onlyShowGalleriesWithTorrents { value |= Self.onlyShowGalleriesWithTorrentsBit }
        if searchLowWeightTags { value |= Self.searchLowWeightTagsBit }
        if searchDownvotedTags { value |= Self.searchDownvotedTagsBit }
        if searchExpungedGalleries { value |= Self.searchExpungedGalleriesBit }
        if disableDefaultFilterLanguage { value |= Self.disableDefaultFilterLanguageBit }
        if disableDefaultFilterUploader { value |= Self.disableDefaultFilterUploaderBit }
        if disableDefaultFilterTags { value |= Self.disableDefaultFilterTagsBit }
        return value
    }

    public static let `default` = SearchAdvancedOptions()
}

/// Search-only request parameters. A nil value means that the corresponding advanced
/// option is disabled, matching Android's `-1` sentinel values.
public struct GallerySearchOptions: Codable, Equatable, Hashable, Sendable {
    public var advanced: SearchAdvancedOptions?
    public var minimumRating: Int?
    public var pageFrom: Int?
    public var pageTo: Int?

    public init(
        advanced: SearchAdvancedOptions? = nil,
        minimumRating: Int? = nil,
        pageFrom: Int? = nil,
        pageTo: Int? = nil
    ) {
        self.advanced = advanced
        self.minimumRating = minimumRating
        self.pageFrom = pageFrom
        self.pageTo = pageTo
    }

    public var isEmpty: Bool {
        advanced == nil && minimumRating == nil && pageFrom == nil && pageTo == nil
    }
}

/// Android-compatible image-search upload state. The bytes only live for the active request and
/// are not included in gallery-list restoration snapshots.
public struct GalleryImageSearchRequest: Codable, Equatable, Hashable, Sendable {
    public var imageData: Data
    public var fileName: String
    public var mimeType: String
    public var useSimilarityScan: Bool
    public var onlySearchCovers: Bool
    public var showExpunged: Bool

    public init(
        imageData: Data,
        fileName: String = "image.jpg",
        mimeType: String = "image/jpeg",
        useSimilarityScan: Bool = true,
        onlySearchCovers: Bool = false,
        showExpunged: Bool = false
    ) {
        self.imageData = imageData
        self.fileName = fileName
        self.mimeType = mimeType
        self.useSimilarityScan = useSimilarityScan
        self.onlySearchCovers = onlySearchCovers
        self.showExpunged = showExpunged
    }

    public var validationMessage: String? {
        if imageData.isEmpty { return "请先选择图片。" }
        if fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "图片文件名无效。"
        }
        return nil
    }
}

/// Converts selector tags into the exact namespace syntax used by Android's SearchBar.
public enum SearchTagSyntax {
    private static let namespacePrefixes: [String: String] = [
        "rows": "n:", "artist": "a:", "cosplayer": "cos:", "character": "c:",
        "female": "f:", "group": "g:", "language": "l:", "male": "m:",
        "misc": "", "mixed": "x:", "other": "o:", "parody": "p:", "reclass": "r:"
    ]

    public static func exactExpression(for rawTag: String) -> String {
        let rawTag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = rawTag.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let prefix = namespacePrefixes[String(parts[0]).lowercased()] else {
            return rawTag
        }
        let tag = String(parts[1]).replacingOccurrences(of: "\"", with: "")
        return prefix + "\"" + tag + "$\""
    }
}

/// UI-facing search state shared by the search form and saved searches.
public struct SearchQuery: Codable, Equatable, Hashable, Sendable {
    public var keyword: String
    public var scope: SearchScope
    public var categories: Set<GalleryCategory>
    public var advanced: SearchAdvancedOptions?
    public var minimumRating: Int?
    public var pageFrom: Int?
    public var pageTo: Int?
    public var selectedTags: [String]

    public init(
        keyword: String = "",
        scope: SearchScope = .normal,
        categories: Set<GalleryCategory> = Set(GalleryCategory.allCases),
        advanced: SearchAdvancedOptions? = nil,
        minimumRating: Int? = nil,
        pageFrom: Int? = nil,
        pageTo: Int? = nil,
        selectedTags: [String] = []
    ) {
        self.keyword = keyword
        self.scope = scope
        self.categories = categories
        self.advanced = advanced
        self.minimumRating = minimumRating
        self.pageFrom = pageFrom
        self.pageTo = pageTo
        self.selectedTags = selectedTags
    }

    public var normalizedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var normalizedTags: [String] {
        var seen = Set<String>()
        return selectedTags.compactMap { rawTag in
            let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, seen.insert(tag).inserted else { return nil }
            return tag
        }
    }

    /// A selected tag can be searched without requiring a second keyword field.
    public var effectiveKeyword: String {
        let values = [normalizedKeyword] + normalizedTags.map(SearchTagSyntax.exactExpression(for:))
        return values.filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var categoryMask: Int {
        categories.reduce(into: 0) { $0 |= $1.rawValue } & GalleryCategory.allMask
    }

    public var validationMessage: String? {
        guard !effectiveKeyword.isEmpty else { return "请输入关键词、上传者或标签。" }
        if let minimumRating, !(2...5).contains(minimumRating) {
            return "最低评分必须在 2 到 5 星之间。"
        }
        if let pageFrom, pageFrom < 1 {
            return "起始页必须大于 0。"
        }
        if let pageTo, pageTo < 1 {
            return "结束页必须大于 0。"
        }
        if let pageFrom, let pageTo, pageFrom > pageTo {
            return "页数范围的起始页不能大于结束页。"
        }
        return nil
    }

    public var listQuery: GalleryListQuery {
        let hasAdvancedFilters = advanced != nil
            || minimumRating != nil
            || pageFrom != nil
            || pageTo != nil
        let searchOptions = GallerySearchOptions(
            advanced: hasAdvancedFilters ? (advanced ?? .default) : nil,
            minimumRating: minimumRating,
            pageFrom: pageFrom,
            pageTo: pageTo
        )
        switch scope {
        case .normal:
            return GalleryListQuery(
                source: .search(effectiveKeyword),
                includedCategoryMask: categoryMask,
                searchOptions: searchOptions.isEmpty ? nil : searchOptions
            )
        case .subscriptions:
            return GalleryListQuery(
                source: .subscriptions,
                includedCategoryMask: categoryMask,
                searchKeyword: effectiveKeyword,
                searchOptions: searchOptions.isEmpty ? nil : searchOptions
            )
        case .uploader:
            return GalleryListQuery(source: .uploader(effectiveKeyword))
        case .tag:
            return GalleryListQuery(source: .tag(effectiveKeyword))
        }
    }
}
