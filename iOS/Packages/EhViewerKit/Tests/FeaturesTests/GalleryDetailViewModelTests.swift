import Domain
import XCTest
@testable import Features

@MainActor
final class GalleryDetailViewModelTests: XCTestCase {
    func testLoadCombinesDetailBookmarkDownloadAndWritesHistory() async {
        var detail = GalleryDetail(gallery: Gallery(gid: 42))
        detail.token = "0123456789"
        detail.spiderInfoPages = 100

        var bookmarkedGallery = detail.gallery
        bookmarkedGallery.pages = 100
        let library = DetailLibraryStub(
            bookmarks: [BookmarkRecord(gallery: bookmarkedGallery, page: 24, time: 500)]
        )
        var download = DownloadInfo(gallery: detail.gallery, state: .downloading)
        download.downloaded = 20
        download.total = 50
        let downloads = DetailDownloadStub(download: download)
        let repository = DetailRepositoryStub(results: [.success(detail)])
        let viewModel = GalleryDetailViewModel(
            gid: 42,
            token: "0123456789",
            repository: repository,
            libraryRepository: library,
            downloadRepository: downloads
        )

        await viewModel.loadIfNeeded()

        XCTAssertEqual(viewModel.detail, detail)
        XCTAssertEqual(viewModel.currentPage, 25)
        XCTAssertEqual(viewModel.readingProgress, 0.25, accuracy: 0.0001)
        XCTAssertEqual(viewModel.downloadProgress ?? -1, 0.4, accuracy: 0.0001)
        let requests = await repository.recordedForceRefreshValues()
        XCTAssertEqual(requests, [false])
        let history = await library.recordedHistory()
        XCTAssertEqual(history.map(\.gid), [42])
    }

    func testFailedRefreshKeepsExistingDetailAndExposesRefreshError() async {
        var detail = GalleryDetail(gallery: Gallery(gid: 7))
        detail.title = "已有内容"
        let repository = DetailRepositoryStub(results: [
            .success(detail),
            .failure(.network(.offline))
        ])
        let viewModel = GalleryDetailViewModel(
            gid: 7,
            token: "0123456789",
            repository: repository,
            libraryRepository: DetailLibraryStub(),
            downloadRepository: DetailDownloadStub()
        )

        await viewModel.loadIfNeeded()
        await viewModel.refresh()

        XCTAssertEqual(viewModel.detail?.title, "已有内容")
        XCTAssertNil(viewModel.error)
        XCTAssertEqual(viewModel.refreshError, .network(.offline))
        let requests = await repository.recordedForceRefreshValues()
        XCTAssertEqual(requests, [false, true])
    }

    func testTagTranslatorUsesNamespaceAndPreservesUnknownTags() {
        let translator = GalleryTagTranslator()

        XCTAssertEqual(translator.namespaceTitle("female"), "女性")
        XCTAssertEqual(translator.translation(namespace: "female", tag: "big breasts"), "巨乳")
        XCTAssertNil(translator.translation(namespace: "artist", tag: "unknown artist"))
    }

    func testSubmittingRatingUpdatesVisibleAverageAndCount() async {
        var detail = GalleryDetail(gallery: Gallery(gid: 9))
        detail.token = "0123456789"
        detail.apiUid = 123
        detail.apiKey = "api-key"
        let repository = DetailRepositoryStub(
            results: [.success(detail)],
            ratingResults: [.success(GalleryRating(rating: 4.2, ratingCount: 88))]
        )
        let viewModel = GalleryDetailViewModel(
            gid: 9,
            token: "0123456789",
            repository: repository,
            libraryRepository: DetailLibraryStub(),
            downloadRepository: DetailDownloadStub()
        )

        await viewModel.loadIfNeeded()
        let submitted = await viewModel.submitRating(4.5)

        XCTAssertTrue(submitted)
        XCTAssertEqual(viewModel.detail?.rating, 4.2)
        XCTAssertEqual(viewModel.detail?.ratingCount, 88)
        XCTAssertTrue(viewModel.detail?.rated == true)
        let ratings = await repository.recordedRatings()
        XCTAssertEqual(ratings, [4.5])
    }
}

private actor DetailRepositoryStub: GalleryDetailRepository {
    private var results: [Result<GalleryDetail, AppError>]
    private var ratingResults: [Result<GalleryRating, AppError>]
    private var forceRefreshValues: [Bool] = []
    private var ratings: [Double] = []

    init(
        results: [Result<GalleryDetail, AppError>],
        ratingResults: [Result<GalleryRating, AppError>] = []
    ) {
        self.results = results
        self.ratingResults = ratingResults
    }

    func fetchGalleryDetail(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> GalleryDetail {
        forceRefreshValues.append(forceRefresh)
        guard !results.isEmpty else { throw AppError.network(.badResponse) }
        return try results.removeFirst().get()
    }

    func recordedForceRefreshValues() -> [Bool] {
        forceRefreshValues
    }

    func rateGallery(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        rating: Double
    ) async throws -> GalleryRating {
        ratings.append(rating)
        guard !ratingResults.isEmpty else { throw AppError.network(.badResponse) }
        return try ratingResults.removeFirst().get()
    }

    func recordedRatings() -> [Double] {
        ratings
    }
}

private actor DetailLibraryStub: LibraryRepository {
    private var bookmarkRecords: [BookmarkRecord]
    private var historyRecords: [HistoryRecord] = []

    init(bookmarks: [BookmarkRecord] = []) {
        bookmarkRecords = bookmarks
    }

    func galleryTags(gid: Int64) async throws -> GalleryTagsRecord? { nil }
    func upsertGalleryTags(_ tags: GalleryTagsRecord) async throws {}
    func history(limit: Int?) async throws -> [HistoryRecord] { historyRecords }
    func upsertHistory(_ record: HistoryRecord, maximumCount: Int) async throws {
        historyRecords.append(record)
    }
    func deleteHistory(gid: Int64) async throws -> Bool { false }
    func clearHistory() async throws { historyRecords.removeAll() }
    func localFavorites() async throws -> [LocalFavoriteRecord] { [] }
    func searchLocalFavorites(titleContaining query: String) async throws -> [LocalFavoriteRecord] { [] }
    func upsertLocalFavorite(_ favorite: LocalFavoriteRecord) async throws {}
    func deleteLocalFavorite(gid: Int64) async throws -> Bool { false }
    func bookmarks() async throws -> [BookmarkRecord] { bookmarkRecords }
    func upsertBookmark(_ bookmark: BookmarkRecord) async throws { bookmarkRecords.append(bookmark) }
    func deleteBookmark(gid: Int64) async throws -> Bool { false }

    func recordedHistory() -> [HistoryRecord] {
        historyRecords
    }
}

private actor DetailDownloadStub: DownloadRepository {
    private var value: DownloadInfo?

    init(download: DownloadInfo? = nil) {
        value = download
    }

    func download(gid: Int64) async throws -> DownloadInfo? { value }
    func downloads(state: DownloadState?, label: String?) async throws -> [DownloadInfo] {
        value.map { [$0] } ?? []
    }
    func upsertDownload(_ download: DownloadInfo) async throws { value = download }
    func deleteDownload(gid: Int64, deleteDirectoryBinding: Bool) async throws -> Bool { false }
    func directoryBinding(gid: Int64) async throws -> DownloadDirectoryBinding? { nil }
    func upsertDirectoryBinding(_ binding: DownloadDirectoryBinding) async throws {}
    func downloadLabels() async throws -> [DownloadLabelRecord] { [] }
    func addDownloadLabel(_ label: String, time: Int64) async throws -> DownloadLabelRecord {
        DownloadLabelRecord(label: label, time: time)
    }
    func renameDownloadLabel(id: Int64, to newName: String) async throws {}
    func deleteDownloadLabel(id: Int64, movingDownloadsTo replacement: String?) async throws {}
}
