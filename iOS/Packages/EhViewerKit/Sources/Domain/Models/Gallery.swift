/// Shared gallery summary used by list, detail, favorite, and download flows.
public struct Gallery: Codable, Equatable, Hashable, Sendable {
    public static let favoriteSlotNotSet = -2

    /// ISO 639-1-like codes used by the Android implementation for title-derived language.
    public enum Language: String, Codable, CaseIterable, Hashable, Sendable {
        case japanese = "JA"
        case english = "EN"
        case chinese = "ZH"
        case dutch = "NL"
        case french = "FR"
        case german = "DE"
        case hungarian = "HU"
        case italian = "IT"
        case korean = "KO"
        case polish = "PL"
        case portuguese = "PT"
        case russian = "RU"
        case spanish = "ES"
        case thai = "TH"
        case vietnamese = "VI"
    }

    public var gid: Int64
    public var token: String?
    public var title: String?
    public var titleJpn: String?
    public var thumb: String?
    public var category: Int
    public var posted: String?
    public var uploader: String?
    public var rating: Double
    public var rated: Bool
    public var simpleTags: [String]?
    public var pages: Int
    public var thumbWidth: Int
    public var thumbHeight: Int
    public var spanSize: Int
    public var spanIndex: Int
    public var spanGroupIndex: Int
    public var tgList: [String]?
    public var simpleLanguage: String?
    public var favoriteSlot: Int
    public var favoriteName: String?

    public init(gid: Int64 = -1) {
        self.gid = gid
        self.token = nil
        self.title = nil
        self.titleJpn = nil
        self.thumb = nil
        self.category = 0
        self.posted = nil
        self.uploader = nil
        self.rating = 0
        self.rated = false
        self.simpleTags = nil
        self.pages = 0
        self.thumbWidth = 0
        self.thumbHeight = 0
        self.spanSize = 0
        self.spanIndex = 0
        self.spanGroupIndex = 0
        self.tgList = nil
        self.simpleLanguage = nil
        self.favoriteSlot = Self.favoriteSlotNotSet
        self.favoriteName = nil
    }

    public var isFavorited: Bool {
        favoriteSlot >= 0
    }

    private enum CodingKeys: String, CodingKey {
        case gid, token, title, titleJpn, thumb, category, posted, uploader, rating, rated
        case simpleTags, pages, thumbWidth, thumbHeight, spanSize, spanIndex, spanGroupIndex
        case tgList, simpleLanguage, favoriteSlot, favoriteName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.gid = try container.decodeIfPresent(Int64.self, forKey: .gid) ?? -1
        self.token = try container.decodeIfPresent(String.self, forKey: .token)
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.titleJpn = try container.decodeIfPresent(String.self, forKey: .titleJpn)
        self.thumb = try container.decodeIfPresent(String.self, forKey: .thumb)
        self.category = try container.decodeIfPresent(Int.self, forKey: .category) ?? 0
        self.posted = try container.decodeIfPresent(String.self, forKey: .posted)
        self.uploader = try container.decodeIfPresent(String.self, forKey: .uploader)
        self.rating = try container.decodeIfPresent(Double.self, forKey: .rating) ?? 0
        self.rated = try container.decodeIfPresent(Bool.self, forKey: .rated) ?? false
        self.simpleTags = try container.decodeIfPresent([String].self, forKey: .simpleTags)
        self.pages = try container.decodeIfPresent(Int.self, forKey: .pages) ?? 0
        self.thumbWidth = try container.decodeIfPresent(Int.self, forKey: .thumbWidth) ?? 0
        self.thumbHeight = try container.decodeIfPresent(Int.self, forKey: .thumbHeight) ?? 0
        self.spanSize = try container.decodeIfPresent(Int.self, forKey: .spanSize) ?? 0
        self.spanIndex = try container.decodeIfPresent(Int.self, forKey: .spanIndex) ?? 0
        self.spanGroupIndex = try container.decodeIfPresent(Int.self, forKey: .spanGroupIndex) ?? 0
        self.tgList = try container.decodeIfPresent([String].self, forKey: .tgList)
        self.simpleLanguage = try container.decodeIfPresent(String.self, forKey: .simpleLanguage)
        self.favoriteSlot = try container.decodeIfPresent(Int.self, forKey: .favoriteSlot)
            ?? Self.favoriteSlotNotSet
        self.favoriteName = try container.decodeIfPresent(String.self, forKey: .favoriteName)
    }
}

/// Source-compatible name used by the Android code and migration notes.
public typealias GalleryInfo = Gallery
