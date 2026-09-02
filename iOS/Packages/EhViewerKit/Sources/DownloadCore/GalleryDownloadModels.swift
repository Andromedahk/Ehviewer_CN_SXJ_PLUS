import Domain
import Foundation

public enum GalleryDownloadPhase: String, Codable, Equatable, Sendable {
    case queued
    case downloading
    case committing
    case paused
    case finished
    case failed
}

public struct GalleryDownloadSnapshot: Identifiable, Equatable, Sendable {
    public let gallery: Gallery
    public let phase: GalleryDownloadPhase
    public let completedPages: Int
    public let totalPages: Int
    public let receivedBytes: Int64
    public let expectedBytes: Int64?
    public let retryCount: Int
    public let prefersOriginalImage: Bool
    public let isReaderSynchronized: Bool
    public let lastError: AppError?

    public var id: Int64 { gallery.gid }

    public var fractionCompleted: Double {
        guard totalPages > 0 else { return 0 }
        return min(1, max(0, Double(completedPages) / Double(totalPages)))
    }

    public init(
        gallery: Gallery,
        phase: GalleryDownloadPhase,
        completedPages: Int,
        totalPages: Int,
        receivedBytes: Int64,
        expectedBytes: Int64?,
        retryCount: Int,
        prefersOriginalImage: Bool,
        isReaderSynchronized: Bool = false,
        lastError: AppError?
    ) {
        self.gallery = gallery
        self.phase = phase
        self.completedPages = max(0, completedPages)
        self.totalPages = max(0, totalPages)
        self.receivedBytes = max(0, receivedBytes)
        self.expectedBytes = expectedBytes.flatMap { $0 > 0 ? $0 : nil }
        self.retryCount = max(0, retryCount)
        self.prefersOriginalImage = prefersOriginalImage
        self.isReaderSynchronized = isReaderSynchronized
        self.lastError = lastError
    }
}

public protocol GalleryDownloadControlling: Sendable {
    func enqueue(gallery: Gallery, priority: Int) async throws
    func pause(gid: Int64) async
    func resume(gid: Int64) async throws
    func retry(gid: Int64) async throws
    func delete(gid: Int64) async throws
    func pauseAll() async
    func resumeAll() async
    func snapshots() async -> [GalleryDownloadSnapshot]
    func updates() async -> AsyncStream<[GalleryDownloadSnapshot]>
    func performBackgroundMaintenance() async -> Bool
    func suspendScheduling() async
    func resumeScheduling() async
}

public extension GalleryDownloadControlling {
    func enqueue(gallery: Gallery) async throws {
        try await enqueue(gallery: gallery, priority: 0)
    }

    func delete(gid: Int64) async throws {
        throw AppError.unsupported(.backgroundExecution)
    }
}

enum GalleryDownloadFailure: String, Codable, Equatable, Error, Sendable {
    case cancelled
    case authentication
    case offline
    case timeout
    case connectionLost
    case rateLimited
    case quotaExceeded
    case remoteProtocolChanged
    case notWritable
    case storageFull
    case invalidImage
    case unknown

    init(_ error: any Error) {
        if let error = error as? ReaderPageNetworkError {
            switch error {
            case .imageQuotaExceeded: self = .quotaExceeded
            case .invalidImageData, .invalidImageURL, .redirectedUnexpectedly: self = .invalidImage
            case .keyMismatch: self = .remoteProtocolChanged
            }
            return
        }
        guard let error = error as? AppError else {
            self = error is CancellationError ? .cancelled : .unknown
            return
        }
        switch error {
        case .cancelled: self = .cancelled
        case .authentication: self = .authentication
        case .network(.offline): self = .offline
        case .network(.timeout): self = .timeout
        case .network(.connectionLost): self = .connectionLost
        case .network(.rateLimited): self = .rateLimited
        case .network: self = .unknown
        case .quotaExceeded: self = .quotaExceeded
        case .remoteProtocolChanged: self = .remoteProtocolChanged
        case .file(.notWritable): self = .notWritable
        case .storageFull: self = .storageFull
        case .file(.invalidFormat), .file(.corrupt): self = .invalidImage
        default: self = .unknown
        }
    }

    var appError: AppError {
        switch self {
        case .cancelled: .cancelled
        case .authentication: .authentication(.required)
        case .offline: .network(.offline)
        case .timeout: .network(.timeout)
        case .connectionLost: .network(.connectionLost)
        case .rateLimited: .network(.rateLimited)
        case .quotaExceeded: .quotaExceeded
        case .remoteProtocolChanged: .remoteProtocolChanged
        case .notWritable: .file(.notWritable)
        case .storageFull: .storageFull
        case .invalidImage: .file(.corrupt)
        case .unknown: .network(.badResponse)
        }
    }

    var isRetryable: Bool {
        switch self {
        case .offline, .timeout, .connectionLost, .rateLimited, .unknown: true
        default: false
        }
    }
}

struct DownloadPageCheckpoint: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case pending
        case preparing
        case transferring
        case completed
        case failed
    }

    var index: Int
    var phase: Phase = .pending
    var attempts = 0
    var receivedBytes: Int64 = 0
    var expectedBytes: Int64?
    var resumeData: Data?
    var fileExtension: String?
    var lastFailure: GalleryDownloadFailure?
    var nextRetryAt: Date?
}

struct GalleryDownloadCheckpoint: Codable, Equatable, Sendable {
    var gallery: Gallery
    /// Stable physical folder binding. Optional so version-1 queues from older builds still decode.
    var directoryName: String? = nil
    var phase: GalleryDownloadPhase
    var priority: Int
    var prefersOriginalImage: Bool
    var createdAt: Date
    var updatedAt: Date
    var pages: [DownloadPageCheckpoint]
    var pageTokens: [Int: String] = [:]
    var previewPageCount = 0
    var previewPerPage = 0
    var showKey: String?
    var lastFailure: GalleryDownloadFailure?
    var readerSynchronized: Bool?
    var readerStartPage: Int?
    /// Captured when the download is first created. Existing downloads never follow later global
    /// storage changes, matching the Android per-gallery binding contract.
    var storageProfileID: String? = nil
    var storageCommitted: Bool? = nil

    var completedPageCount: Int { pages.lazy.filter { $0.phase == .completed }.count }
    var retryCount: Int { pages.reduce(0) { $0 + max(0, $1.attempts - 1) } }
    var receivedBytes: Int64 { pages.reduce(0) { $0 + max(0, $1.receivedBytes) } }
    var expectedBytes: Int64? {
        guard pages.allSatisfy({ $0.expectedBytes != nil || $0.phase == .completed }) else {
            return nil
        }
        return pages.reduce(0) { $0 + max(0, $1.expectedBytes ?? $1.receivedBytes) }
    }

    var snapshot: GalleryDownloadSnapshot {
        GalleryDownloadSnapshot(
            gallery: gallery,
            phase: phase,
            completedPages: completedPageCount,
            totalPages: pages.count,
            receivedBytes: receivedBytes,
            expectedBytes: expectedBytes,
            retryCount: retryCount,
            prefersOriginalImage: prefersOriginalImage,
            isReaderSynchronized: readerSynchronized == true,
            lastError: lastFailure?.appError
        )
    }
}

struct PersistedDownloadQueue: Codable, Sendable {
    static let currentVersion = 1

    var version = currentVersion
    var downloads: [GalleryDownloadCheckpoint]
}

struct DownloadJobID: Codable, Hashable, Sendable {
    let gid: Int64
    let pageIndex: Int
}
