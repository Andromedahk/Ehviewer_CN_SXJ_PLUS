import Foundation

public struct ReaderTokenPage: Equatable, Sendable {
    public let pageCount: Int
    public let previewPageCount: Int
    public let previewPerPage: Int
    public let pageTokens: [Int: String]

    public init(
        pageCount: Int,
        previewPageCount: Int,
        previewPerPage: Int,
        pageTokens: [Int: String]
    ) {
        self.pageCount = pageCount
        self.previewPageCount = previewPageCount
        self.previewPerPage = previewPerPage
        self.pageTokens = pageTokens
    }
}

public struct ReaderResolvedPage: Equatable, Sendable {
    public let imageURL: String
    public let refererURL: String
    public let showKey: String?
    public let permitsRedirect: Bool

    public init(
        imageURL: String,
        refererURL: String,
        showKey: String? = nil,
        permitsRedirect: Bool = false
    ) {
        self.imageURL = imageURL
        self.refererURL = refererURL
        self.showKey = showKey
        self.permitsRedirect = permitsRedirect
    }
}

public struct ReaderDownloadProgress: Equatable, Sendable {
    public let receivedBytes: Int64
    public let totalBytes: Int64?

    public init(receivedBytes: Int64, totalBytes: Int64?) {
        self.receivedBytes = max(0, receivedBytes)
        if let totalBytes, totalBytes > 0 {
            self.totalBytes = totalBytes
        } else {
            self.totalBytes = nil
        }
    }

    public var fractionCompleted: Double? {
        guard let totalBytes else { return nil }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }
}

public struct ReaderPagePayload: Equatable, Sendable {
    public let data: Data
    public let contentType: String?
    public let fileExtension: String?

    public init(data: Data, contentType: String? = nil, fileExtension: String? = nil) {
        self.data = data
        self.contentType = contentType
        self.fileExtension = fileExtension
    }
}

public enum ReaderPageOrigin: String, Codable, Equatable, Sendable {
    case cache
    case downloadDirectory
    case archive
    case smb
    case network
}

public struct ReaderPageContent: Equatable, Sendable {
    public let data: Data
    public let contentType: String?
    public let fileExtension: String?
    public let origin: ReaderPageOrigin

    public init(
        data: Data,
        contentType: String? = nil,
        fileExtension: String? = nil,
        origin: ReaderPageOrigin
    ) {
        self.data = data
        self.contentType = contentType
        self.fileExtension = fileExtension
        self.origin = origin
    }
}

public enum ReaderPageNetworkError: Error, Equatable, Sendable {
    case keyMismatch
    case imageQuotaExceeded
    case invalidImageURL
    case redirectedUnexpectedly
    case invalidImageData
}

/// Network boundary used by ReaderCore. The concrete E/EX implementation owns HTML/API fields,
/// referers, cookies and URLSession behavior.
public protocol ReaderPageNetwork: Sendable {
    func fetchTokenPage(
        gallery: Gallery,
        previewPage: Int
    ) async throws -> ReaderTokenPage

    func resolvePage(
        gallery: Gallery,
        index: Int,
        pageToken: String,
        previousPageToken: String?,
        showKey: String?,
        forceHTML: Bool,
        prefersOriginal: Bool
    ) async throws -> ReaderResolvedPage

    func downloadPage(
        _ page: ReaderResolvedPage,
        progress: @escaping @Sendable (ReaderDownloadProgress) async -> Void
    ) async throws -> ReaderPagePayload
}

/// Page bytes may come from a local download, SMB staging, an archive or the read cache. The
/// implementation decides the lookup order; ReaderCore only distinguishes a hit from a miss.
public protocol ReaderPageStore: Sendable {
    func loadPage(gallery: Gallery, index: Int) async throws -> ReaderPageContent?
    func storePage(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload
    ) async throws -> ReaderPageContent
    func removePage(gallery: Gallery, index: Int) async throws
}

/// Persists the Android-compatible `.ehviewer` state containing progress and page tokens.
public protocol ReaderProgressStore: Sendable {
    func loadProgress(gallery: Gallery) async throws -> SpiderInfo?
    func saveProgress(_ progress: SpiderInfo, gallery: Gallery) async throws
}
