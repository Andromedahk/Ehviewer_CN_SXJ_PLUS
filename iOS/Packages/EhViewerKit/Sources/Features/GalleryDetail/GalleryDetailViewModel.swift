import Domain
import Foundation

@MainActor
public final class GalleryDetailViewModel: ObservableObject {
    @Published public private(set) var detail: GalleryDetail?
    @Published public private(set) var bookmark: BookmarkRecord?
    @Published public private(set) var downloadInfo: DownloadInfo?
    @Published public private(set) var error: AppError?
    @Published public private(set) var refreshError: AppError?
    @Published public private(set) var isLoading = false
    @Published public private(set) var isSubmittingRating = false
    @Published public private(set) var ratingError: AppError?

    public let gid: Int64
    private let token: String
    private let repository: any GalleryDetailRepository
    private let libraryRepository: any LibraryRepository
    private let downloadRepository: any DownloadRepository
    private var hasLoaded = false

    public init(
        gid: Int64,
        token: String,
        repository: any GalleryDetailRepository,
        libraryRepository: any LibraryRepository,
        downloadRepository: any DownloadRepository
    ) {
        self.gid = gid
        self.token = token
        self.repository = repository
        self.libraryRepository = libraryRepository
        self.downloadRepository = downloadRepository
    }

    public var currentPage: Int? {
        guard let bookmark else { return nil }
        let pageCount = detail?.pageCount ?? bookmark.gallery.pages
        guard pageCount > 0 else { return max(1, bookmark.page + 1) }
        return min(max(1, bookmark.page + 1), pageCount)
    }

    public var tokenValue: String { token }

    public var readingProgress: Double {
        guard let currentPage, let pageCount = detail?.pageCount, pageCount > 0 else { return 0 }
        return min(1, max(0, Double(currentPage) / Double(pageCount)))
    }

    public var downloadProgress: Double? {
        guard let downloadInfo, downloadInfo.total > 0 else { return nil }
        return min(1, max(0, Double(downloadInfo.downloaded) / Double(downloadInfo.total)))
    }

    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await load(forceRefresh: false)
    }

    public func refresh() async {
        await load(forceRefresh: true)
    }

    public func dismissRefreshError() {
        refreshError = nil
    }

    public func dismissRatingError() {
        ratingError = nil
    }

    @discardableResult
    public func submitRating(_ rating: Double) async -> Bool {
        guard !isSubmittingRating else { return false }
        guard var detail, detail.apiUid >= 0, let apiKey = detail.apiKey, !apiKey.isEmpty else {
            ratingError = .authentication(.required)
            return false
        }

        isSubmittingRating = true
        ratingError = nil
        defer { isSubmittingRating = false }
        do {
            let result = try await repository.rateGallery(
                gid: gid,
                token: token,
                apiUID: detail.apiUid,
                apiKey: apiKey,
                rating: rating
            )
            detail.rating = result.rating
            detail.ratingCount = result.ratingCount
            detail.rated = true
            self.detail = detail
            return true
        } catch {
            let mapped = Self.map(error)
            if mapped != .cancelled { ratingError = mapped }
            return false
        }
    }

    private func load(forceRefresh: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        if forceRefresh { refreshError = nil }

        async let localSnapshot = Self.loadLocalSnapshot(
            gid: gid,
            libraryRepository: libraryRepository,
            downloadRepository: downloadRepository
        )

        do {
            let fetched = try await repository.fetchGalleryDetail(
                gid: gid,
                token: token,
                forceRefresh: forceRefresh
            )
            let local = await localSnapshot
            detail = fetched
            bookmark = local.bookmark
            downloadInfo = local.downloadInfo
            hasLoaded = true

            let timestamp = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
            try? await libraryRepository.upsertHistory(
                HistoryRecord(gallery: fetched.gallery, time: timestamp),
                maximumCount: 100
            )
        } catch {
            _ = await localSnapshot
            let mapped = Self.map(error)
            if mapped != .cancelled {
                if detail == nil {
                    self.error = mapped
                } else {
                    refreshError = mapped
                }
            }
            hasLoaded = true
        }
        isLoading = false
    }

    private nonisolated static func loadLocalSnapshot(
        gid: Int64,
        libraryRepository: any LibraryRepository,
        downloadRepository: any DownloadRepository
    ) async -> LocalSnapshot {
        async let bookmarks = try? libraryRepository.bookmarks()
        async let download = try? downloadRepository.download(gid: gid)
        let loadedBookmarks = await bookmarks ?? []
        return LocalSnapshot(
            bookmark: loadedBookmarks
                .filter { $0.gid == gid }
                .max(by: { $0.time < $1.time }),
            downloadInfo: await download ?? nil
        )
    }

    private nonisolated static func map(_ error: any Error) -> AppError {
        if let appError = error as? AppError { return appError }
        if error is CancellationError { return .cancelled }
        return .network(.badResponse)
    }
}

private struct LocalSnapshot: Sendable {
    let bookmark: BookmarkRecord?
    let downloadInfo: DownloadInfo?
}
