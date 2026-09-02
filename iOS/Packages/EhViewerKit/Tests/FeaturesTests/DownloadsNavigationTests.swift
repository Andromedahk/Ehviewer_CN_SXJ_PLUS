import Domain
import DownloadCore
import XCTest
@testable import Features

final class DownloadsNavigationTests: XCTestCase {
    func testDownloadedItemUsesCheckpointGalleryWhenOpeningReader() {
        var persistedGallery = Gallery(gid: 596_447)
        persistedGallery.token = "3894f02c20"
        persistedGallery.title = "Persisted title"

        var checkpointGallery = Gallery(gid: 596_447)
        checkpointGallery.token = "3894f02c20"
        checkpointGallery.title = "Downloaded gallery"
        checkpointGallery.pages = 24

        let snapshot = GalleryDownloadSnapshot(
            gallery: checkpointGallery,
            phase: .finished,
            completedPages: 24,
            totalPages: 24,
            receivedBytes: 1_024,
            expectedBytes: 1_024,
            retryCount: 0,
            prefersOriginalImage: false,
            lastError: nil
        )
        let item = DownloadListItem(
            info: DownloadInfo(gallery: persistedGallery, state: .finished),
            snapshot: snapshot
        )

        XCTAssertEqual(item.galleryForReading.gid, 596_447)
        XCTAssertEqual(item.galleryForReading.token, "3894f02c20")
        XCTAssertEqual(item.galleryForReading.title, "Downloaded gallery")
        XCTAssertEqual(item.galleryForReading.pages, 24)
    }

    func testDownloadedItemRepairsMissingCheckpointMetadataFromPersistedRow() {
        var persistedGallery = Gallery(gid: 42)
        persistedGallery.token = "0123456789"
        persistedGallery.title = "Local download"

        var checkpointGallery = Gallery(gid: 42)
        checkpointGallery.pages = 3
        let snapshot = GalleryDownloadSnapshot(
            gallery: checkpointGallery,
            phase: .paused,
            completedPages: 2,
            totalPages: 3,
            receivedBytes: 512,
            expectedBytes: nil,
            retryCount: 0,
            prefersOriginalImage: false,
            lastError: nil
        )
        let item = DownloadListItem(
            info: DownloadInfo(gallery: persistedGallery, state: .none),
            snapshot: snapshot
        )

        XCTAssertEqual(item.galleryForReading.token, "0123456789")
        XCTAssertEqual(item.galleryForReading.title, "Local download")
        XCTAssertEqual(item.galleryForReading.pages, 3)
    }
}
