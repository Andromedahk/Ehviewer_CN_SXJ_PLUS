public struct GalleryTagGroup: Codable, Equatable, Hashable, Sendable {
    public var groupName: String?
    public private(set) var tags: [String]

    public init(groupName: String? = nil, tags: [String] = []) {
        self.groupName = groupName
        self.tags = tags
    }

    public var count: Int { tags.count }

    public mutating func addTag(_ tag: String) {
        tags.append(tag)
    }

    public func tag(at index: Int) -> String? {
        guard tags.indices.contains(index) else { return nil }
        return tags[index]
    }
}

public struct Comment: Codable, Equatable, Hashable, Sendable {
    public var id: Int64
    public var score: Int
    public var editable: Bool
    public var voteUpAble: Bool
    public var voteUpEd: Bool
    public var voteDownAble: Bool
    public var voteDownEd: Bool
    public var voteState: String?
    public var time: Int64
    public var user: String?
    public var comment: String?
    public var lastEdited: Int64

    public init(id: Int64 = 0) {
        self.id = id
        self.score = 0
        self.editable = false
        self.voteUpAble = false
        self.voteUpEd = false
        self.voteDownAble = false
        self.voteDownEd = false
        self.voteState = nil
        self.time = 0
        self.user = nil
        self.comment = nil
        self.lastEdited = 0
    }
}

public struct CommentList: Codable, Equatable, Hashable, Sendable {
    public var comments: [Comment]
    public var hasMore: Bool

    public init(comments: [Comment] = [], hasMore: Bool = false) {
        self.comments = comments
        self.hasMore = hasMore
    }

    public mutating func delete(at index: Int) {
        guard comments.indices.contains(index) else { return }
        comments.remove(at: index)
    }
}

public struct GalleryPreview: Codable, Equatable, Hashable, Sendable {
    public static let unsetClipValue = Int.min

    public var imageKey: String?
    public var imageUrl: String?
    public var pageUrl: String?
    public var position: Int
    public var offsetX: Int
    public var offsetY: Int
    public var clipWidth: Int
    public var clipHeight: Int

    public init(position: Int = 0) {
        self.imageKey = nil
        self.imageUrl = nil
        self.pageUrl = nil
        self.position = position
        self.offsetX = Self.unsetClipValue
        self.offsetY = Self.unsetClipValue
        self.clipWidth = Self.unsetClipValue
        self.clipHeight = Self.unsetClipValue
    }
}

public struct GalleryPreviewResult: Codable, Equatable, Hashable, Sendable {
    public let pages: Int
    public let previews: [GalleryPreview]

    public init(pages: Int, previews: [GalleryPreview]) {
        self.pages = pages
        self.previews = previews
    }
}

public struct ImagePageResult: Codable, Equatable, Hashable, Sendable {
    public let imageUrl: String
    public let skipHathKey: String?
    public let originImageUrl: String?
    public let showKey: String

    public init(
        imageUrl: String,
        skipHathKey: String? = nil,
        originImageUrl: String? = nil,
        showKey: String
    ) {
        self.imageUrl = imageUrl
        self.skipHathKey = skipHathKey
        self.originImageUrl = originImageUrl
        self.showKey = showKey
    }

    public var imageURL: String { imageUrl }
    public var originImageURL: String? { originImageUrl }
}

public struct ImagePageAPIResult: Codable, Equatable, Hashable, Sendable {
    public let imageUrl: String
    public let otherImageUrl: String?
    public let skipHathKey: String?
    public let originImageUrl: String?

    public init(
        imageUrl: String,
        otherImageUrl: String? = nil,
        skipHathKey: String? = nil,
        originImageUrl: String? = nil
    ) {
        self.imageUrl = imageUrl
        self.otherImageUrl = otherImageUrl
        self.skipHathKey = skipHathKey
        self.originImageUrl = originImageUrl
    }

    public var imageURL: String { imageUrl }
    public var otherImageURL: String? { otherImageUrl }
    public var originImageURL: String? { originImageUrl }
}

public struct GalleryDetailURLResult: Codable, Equatable, Hashable, Sendable {
    public let gid: Int64
    public let token: String

    public init(gid: Int64, token: String) {
        self.gid = gid
        self.token = token
    }
}

public struct GalleryPageURLResult: Codable, Equatable, Hashable, Sendable {
    public let gid: Int64
    public let pageToken: String
    public let page: Int

    public init(gid: Int64, pageToken: String, page: Int) {
        self.gid = gid
        self.pageToken = pageToken
        self.page = page
    }

    public var pToken: String { pageToken }
}

public struct ArchiveOption: Codable, Equatable, Hashable, Sendable {
    public let resolution: String
    public let name: String

    public init(resolution: String, name: String) {
        self.resolution = resolution
        self.name = name
    }
}

public struct ArchiveResult: Codable, Equatable, Hashable, Sendable {
    public let parameterOr: String
    public let options: [ArchiveOption]

    public init(parameterOr: String, options: [ArchiveOption]) {
        self.parameterOr = parameterOr
        self.options = options
    }
}

public struct ArchiverData: Codable, Equatable, Hashable, Sendable {
    public var funds: String?
    public var originalCost: String?
    public var originalSize: String?
    public var originalURL: String?
    public var resampleCost: String?
    public var resampleSize: String?
    public var resampleURL: String?

    public init(
        funds: String? = nil,
        originalCost: String? = nil,
        originalSize: String? = nil,
        originalURL: String? = nil,
        resampleCost: String? = nil,
        resampleSize: String? = nil,
        resampleURL: String? = nil
    ) {
        self.funds = funds
        self.originalCost = originalCost
        self.originalSize = originalSize
        self.originalURL = originalURL
        self.resampleCost = resampleCost
        self.resampleSize = resampleSize
        self.resampleURL = resampleURL
    }

    public var originalUrl: String? {
        get { originalURL }
        set { originalURL = newValue }
    }

    public var resampleUrl: String? {
        get { resampleURL }
        set { resampleURL = newValue }
    }
}

public struct TorrentInfo: Codable, Equatable, Hashable, Sendable {
    public let url: String
    public let name: String
    public let posted: String

    public init(url: String, name: String, posted: String) {
        self.url = url
        self.name = name
        self.posted = posted
    }
}

public struct NewVersion: Codable, Equatable, Hashable, Sendable {
    public var versionUrl: String?
    public var versionName: String?

    public init(versionUrl: String? = nil, versionName: String? = nil) {
        self.versionUrl = versionUrl
        self.versionName = versionName
    }
}

/// API-only gallery summary returned by the JSON endpoint.
public struct GalleryAPIInfo: Codable, Equatable, Hashable, Sendable {
    public var gid: Int64
    public var token: String?
    public var archiverKey: String?
    public var title: String?
    public var titleJpn: String?
    public var category: Int
    public var thumb: String?
    public var uploader: String?
    public var posted: Int64
    public var filecount: Int
    public var filesize: Int64
    public var expunged: Bool
    public var rating: Double
    public var torrentcount: Int
    public var tags: [String]?

    public init(gid: Int64 = -1) {
        self.gid = gid
        self.token = nil
        self.archiverKey = nil
        self.title = nil
        self.titleJpn = nil
        self.category = 0
        self.thumb = nil
        self.uploader = nil
        self.posted = 0
        self.filecount = 0
        self.filesize = 0
        self.expunged = false
        self.rating = 0
        self.torrentcount = 0
        self.tags = nil
    }
}

public typealias GalleryComment = Comment
public typealias GalleryCommentList = CommentList
public typealias GalleryApiInfo = GalleryAPIInfo
public typealias Torrent = TorrentInfo
