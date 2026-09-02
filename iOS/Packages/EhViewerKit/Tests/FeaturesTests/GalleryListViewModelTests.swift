import Domain
import XCTest
@testable import Features

@MainActor
final class GalleryListViewModelTests: XCTestCase {
    func testCursorPaginationDeduplicatesGalleriesAndStopsAtTheEnd() async {
        let repository = GalleryRepositoryStub(galleryResults: [
            .success(result(gids: [1, 2], pages: -1, nextHref: "https://e-hentai.org/?next=2")),
            .success(result(gids: [2, 3], pages: -1, nextHref: nil))
        ])
        let viewModel = GalleryListViewModel(
            query: GalleryListQuery(source: .home),
            repository: repository
        )

        await viewModel.loadIfNeeded()
        XCTAssertEqual(viewModel.galleries.map(\.gid), [1, 2])
        XCTAssertTrue(viewModel.canLoadMore)

        await viewModel.loadNext()
        XCTAssertEqual(viewModel.galleries.map(\.gid), [1, 2, 3])
        XCTAssertFalse(viewModel.canLoadMore)
        XCTAssertTrue(viewModel.hasReachedPaginationEnd)
        XCTAssertNil(viewModel.paginationRequestID)
        XCTAssertNil(viewModel.paginationError)
    }

    func testPaginationStopsWhenServerReturnsNoNewGalleries() async {
        let unchangedCursor = "https://e-hentai.org/?next=2"
        let repository = GalleryRepositoryStub(galleryResults: [
            .success(result(gids: [1, 2], pages: -1, nextHref: unchangedCursor)),
            .success(result(gids: [1, 2], pages: -1, nextHref: unchangedCursor))
        ])
        let viewModel = GalleryListViewModel(
            query: GalleryListQuery(source: .home),
            repository: repository
        )

        await viewModel.loadIfNeeded()
        XCTAssertEqual(viewModel.paginationRequestID, "cursor:\(unchangedCursor)")
        await viewModel.loadNext()
        await viewModel.loadNext()

        XCTAssertEqual(viewModel.galleries.map(\.gid), [1, 2])
        XCTAssertTrue(viewModel.hasReachedPaginationEnd)
        XCTAssertFalse(viewModel.canLoadMore)
        XCTAssertNil(viewModel.paginationRequestID)
        let requests = await repository.galleryRequests()
        XCTAssertEqual(requests.count, 2)
    }

    func testCategorySelectionReloadsWithIncludedAndroidMask() async {
        let repository = GalleryRepositoryStub(galleryResults: [
            .success(result(gids: [1], pages: 1)),
            .success(result(gids: [2], pages: 1))
        ])
        let viewModel = GalleryListViewModel(
            query: GalleryListQuery(source: .home),
            repository: repository
        )
        await viewModel.loadIfNeeded()
        await viewModel.applyCategories([.doujinshi, .manga])

        XCTAssertEqual(viewModel.query.includedCategoryMask, 0x006)
        XCTAssertEqual(viewModel.galleries.map(\.gid), [2])
        let requests = await repository.galleryRequests()
        XCTAssertEqual(requests.last?.query.includedCategoryMask, 0x006)
        XCTAssertEqual(requests.last?.forceRefresh, true)
    }

    func testDateJumpUsesCurrentNextCursorAndReplacesTheVisiblePage() async {
        let cursor = "https://e-hentai.org/?next=456"
        let repository = GalleryRepositoryStub(galleryResults: [
            .success(result(gids: [1], pages: -1, nextHref: cursor)),
            .success(result(gids: [9], pages: -1, nextHref: nil))
        ])
        let viewModel = GalleryListViewModel(
            query: GalleryListQuery(source: .home),
            repository: repository
        )
        await viewModel.loadIfNeeded()
        await viewModel.jump(to: .relative(.twoWeeks))

        XCTAssertEqual(viewModel.galleries.map(\.gid), [9])
        let requests = await repository.galleryRequests()
        XCTAssertEqual(
            requests.last?.page,
            .dateJump(baseCursor: cursor, target: .relative(.twoWeeks))
        )
    }

    func testTopListNavigationResolvesGalleryUploaderAndSearchDestinations() {
        XCTAssertEqual(
            TopListNavigationResolver.destination(
                for: TopListItem(value: "Gallery", href: "https://e-hentai.org/g/596447/3894f02c20/"),
                type: .gallery
            ),
            .gallery(gid: 596_447, token: "3894f02c20")
        )
        XCTAssertEqual(
            TopListNavigationResolver.destination(
                for: TopListItem(value: "Somebody", href: "https://e-hentai.org/uploader/Somebody"),
                type: .uploader
            ),
            .list(GalleryListQuery(source: .uploader("Somebody")))
        )
        XCTAssertEqual(
            TopListNavigationResolver.destination(
                for: TopListItem(value: "fallback", href: "https://e-hentai.org/unknown"),
                type: .tagging
            ),
            .list(GalleryListQuery(source: .search("fallback")))
        )
    }

    func testImageSearchLoadsOnceAndRestoresWithoutUploadingAgain() async {
        let next = "https://e-hentai.org/?next=9"
        let repository = GalleryRepositoryStub(
            galleryResults: [],
            imageResults: [.success(result(gids: [7, 8], pages: -1, nextHref: next))]
        )
        let request = GalleryImageSearchRequest(imageData: Data("image".utf8))
        let viewModel = GalleryListViewModel(
            query: GalleryListQuery(source: .imageSearch),
            repository: repository,
            imageSearchRequest: request
        )
        await viewModel.loadIfNeeded()
        XCTAssertEqual(viewModel.galleries.map(\.gid), [7, 8])
        let imageRequestCount = await repository.imageRequestCount()
        XCTAssertEqual(imageRequestCount, 1)

        let restoredRepository = GalleryRepositoryStub(galleryResults: [])
        let restored = GalleryListViewModel(
            query: GalleryListQuery(source: .imageSearch),
            repository: restoredRepository,
            restoredSnapshot: viewModel.snapshot
        )
        await restored.loadIfNeeded()
        XCTAssertEqual(restored.galleries.map(\.gid), [7, 8])
        XCTAssertTrue(restored.canLoadMore)
        XCTAssertFalse(restored.allowsRefresh)
        let restoredImageRequestCount = await restoredRepository.imageRequestCount()
        XCTAssertEqual(restoredImageRequestCount, 0)
    }

    private func result(
        gids: [Int64],
        pages: Int,
        nextHref: String? = nil
    ) -> GalleryListResult {
        GalleryListResult(
            pages: pages,
            nextHref: nextHref,
            galleries: gids.map(Gallery.init(gid:))
        )
    }
}

private actor GalleryRepositoryStub: GalleryListRepository {
    struct Request: Sendable {
        let query: GalleryListQuery
        let page: GalleryListPage
        let forceRefresh: Bool
    }

    private var results: [Result<GalleryListResult, AppError>]
    private var imageResults: [Result<GalleryListResult, AppError>]
    private var requests: [Request] = []
    private var imageRequests = 0

    init(
        galleryResults: [Result<GalleryListResult, AppError>],
        imageResults: [Result<GalleryListResult, AppError>] = []
    ) {
        results = galleryResults
        self.imageResults = imageResults
    }

    func searchGalleriesByImage(
        _ request: GalleryImageSearchRequest
    ) async throws -> GalleryListResult {
        imageRequests += 1
        guard !imageResults.isEmpty else { throw AppError.network(.badResponse) }
        return try imageResults.removeFirst().get()
    }

    func fetchGalleries(
        query: GalleryListQuery,
        page: GalleryListPage,
        forceRefresh: Bool
    ) async throws -> GalleryListResult {
        requests.append(Request(query: query, page: page, forceRefresh: forceRefresh))
        guard !results.isEmpty else { throw AppError.network(.badResponse) }
        return try results.removeFirst().get()
    }

    func fetchTopLists(forceRefresh: Bool) async throws -> TopListDetail {
        throw AppError.network(.badResponse)
    }

    func galleryRequests() -> [Request] {
        requests
    }

    func imageRequestCount() -> Int {
        imageRequests
    }
}
