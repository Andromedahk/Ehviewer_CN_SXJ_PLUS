/// Detailed gallery data. The common summary is composed instead of inherited so the value stays
/// a regular Swift struct and can cross actor boundaries without reference identity.
public struct GalleryDetail: Codable, Equatable, Hashable, Sendable {
    public var gallery: Gallery
    public var apiUid: Int64
    public var apiKey: String?
    public var torrentCount: Int
    public var torrentUrl: String?
    public var archiveUrl: String?
    public var parent: String?
    public var visible: String?
    public var language: String?
    public var size: String?
    public var spiderInfoPages: Int
    public var favoriteCount: Int
    public var isFavorited: Bool
    public var ratingCount: Int
    public var tags: [GalleryTagGroup]
    public var comments: CommentList?
    public var previewPages: Int
    public var spiderInfoPreviewPages: Int
    public var previewSet: [GalleryPreview]
    public var spiderInfoPreviewSet: [GalleryPreview]
    public var newVersions: [NewVersion]?

    public init(gallery: Gallery = Gallery()) {
        self.gallery = gallery
        self.apiUid = -1
        self.apiKey = nil
        self.torrentCount = 0
        self.torrentUrl = nil
        self.archiveUrl = nil
        self.parent = nil
        self.visible = nil
        self.language = nil
        self.size = nil
        self.spiderInfoPages = 0
        self.favoriteCount = 0
        self.isFavorited = false
        self.ratingCount = 0
        self.tags = []
        self.comments = nil
        self.previewPages = 0
        self.spiderInfoPreviewPages = 0
        self.previewSet = []
        self.spiderInfoPreviewSet = []
        self.newVersions = nil
    }

    public var gid: Int64 {
        get { gallery.gid }
        set { gallery.gid = newValue }
    }

    public var title: String? {
        get { gallery.title }
        set { gallery.title = newValue }
    }

    public var token: String? {
        get { gallery.token }
        set { gallery.token = newValue }
    }

    public var titleJpn: String? {
        get { gallery.titleJpn }
        set { gallery.titleJpn = newValue }
    }

    public var thumb: String? {
        get { gallery.thumb }
        set { gallery.thumb = newValue }
    }

    public var category: Int {
        get { gallery.category }
        set { gallery.category = newValue }
    }

    public var posted: String? {
        get { gallery.posted }
        set { gallery.posted = newValue }
    }

    public var uploader: String? {
        get { gallery.uploader }
        set { gallery.uploader = newValue }
    }

    public var rating: Double {
        get { gallery.rating }
        set { gallery.rating = newValue }
    }

    public var rated: Bool {
        get { gallery.rated }
        set { gallery.rated = newValue }
    }

    public var simpleTags: [String]? {
        get { gallery.simpleTags }
        set { gallery.simpleTags = newValue }
    }

    public var pages: Int {
        get { gallery.pages }
        set { gallery.pages = newValue }
    }

    public var simpleLanguage: String? {
        get { gallery.simpleLanguage }
        set { gallery.simpleLanguage = newValue }
    }

    public var favoriteSlot: Int {
        get { gallery.favoriteSlot }
        set { gallery.favoriteSlot = newValue }
    }

    public var favoriteName: String? {
        get { gallery.favoriteName }
        set { gallery.favoriteName = newValue }
    }

    public var pageCount: Int {
        spiderInfoPages > 0 ? spiderInfoPages : gallery.pages
    }
}
