/// Persisted and transient state for a gallery download.
public struct DownloadInfo: Codable, Equatable, Hashable, Sendable {
    public enum State: Codable, Equatable, Hashable, Sendable {
        case invalid
        case none
        case waiting
        case downloading
        case finished
        case failed
        case updating
        case goToNew
        case unknown(Int)

        public init(rawValue: Int) {
            switch rawValue {
            case -1: self = .invalid
            case 0: self = .none
            case 1: self = .waiting
            case 2: self = .downloading
            case 3: self = .finished
            case 4: self = .failed
            case 5: self = .updating
            case 6: self = .goToNew
            default: self = .unknown(rawValue)
            }
        }

        public var rawValue: Int {
            switch self {
            case .invalid: -1
            case .none: 0
            case .waiting: 1
            case .downloading: 2
            case .finished: 3
            case .failed: 4
            case .updating: 5
            case .goToNew: 6
            case let .unknown(value): value
            }
        }

        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(Int.self))
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    public var gallery: Gallery
    public var state: State
    public var legacy: Int
    public var time: Int64
    public var label: String?
    public var archiveUri: String?

    // Runtime-only counters retained here to match the Android model. They are Codable so
    // checkpoint/diagnostic snapshots can preserve them, but persistence adapters may omit them.
    public var speed: Int64
    public var remaining: Int64
    public var finished: Int
    public var downloaded: Int
    public var total: Int
    public var fileSize: Int64

    public init(gallery: Gallery = Gallery()) {
        self.gallery = gallery
        self.state = .none
        self.legacy = 0
        self.time = 0
        self.label = nil
        self.archiveUri = nil
        self.speed = 0
        self.remaining = 0
        self.finished = 0
        self.downloaded = 0
        self.total = 0
        self.fileSize = -1
    }

    public init(gallery: Gallery, state: State, label: String? = nil) {
        self.init(gallery: gallery)
        self.state = state
        self.label = label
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

    public var pages: Int {
        get { gallery.pages }
        set { gallery.pages = newValue }
    }
}

public typealias DownloadState = DownloadInfo.State
