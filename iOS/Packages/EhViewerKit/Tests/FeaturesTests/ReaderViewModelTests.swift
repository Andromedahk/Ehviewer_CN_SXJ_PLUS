import Domain
import Foundation
import ReaderCore
import XCTest
@testable import Features

@MainActor
final class ReaderViewModelTests: XCTestCase {
    func testReaderViewModelStartsAtRequestedPageAndPersistsClampedJump() async throws {
        var gallery = Gallery(gid: 42)
        gallery.token = "0123456789"
        gallery.pages = 4
        let pageStore = ReaderUITestPageStore()
        let progressStore = ReaderUITestProgressStore()
        let recorder = ReaderUIProgressRecorder()
        let session = ReaderSession(
            gallery: gallery,
            network: ReaderUITestNetwork(pageCount: 4),
            pageStore: pageStore,
            progressStore: progressStore,
            configuration: ReaderSessionConfiguration(prefetchPageCount: 0)
        )
        let model = ReaderViewModel(
            session: session,
            configuration: ReaderConfiguration(startPosition: "topRight"),
            initialPage: 2,
            progressSink: { page in await recorder.append(page) }
        )

        await model.start()
        XCTAssertEqual(model.visiblePage, 2)
        let initialRecordedPage = await recorder.last()
        XCTAssertEqual(initialRecordedPage, 2)

        model.jump(to: 99)
        var persisted = false
        for _ in 0..<100 {
            let recordedPage = await recorder.last()
            let storedPage = await progressStore.value()?.startPage
            if recordedPage == 3, storedPage == 3 {
                persisted = true
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(persisted)
        XCTAssertEqual(model.visiblePage, 3)
        await model.stop()
    }

    func testVisualStartPositionDoesNotOverrideRestoredGalleryPage() async throws {
        var gallery = Gallery(gid: 43)
        gallery.token = "0123456789"
        gallery.pages = 4
        var progress = SpiderInfo(gid: gallery.gid, token: gallery.token)
        progress.pages = 4
        progress.startPage = 3
        let session = ReaderSession(
            gallery: gallery,
            network: ReaderUITestNetwork(pageCount: 4),
            pageStore: ReaderUITestPageStore(),
            progressStore: ReaderUITestProgressStore(stored: progress),
            configuration: ReaderSessionConfiguration(prefetchPageCount: 0)
        )
        let model = ReaderViewModel(
            session: session,
            configuration: ReaderConfiguration(startPosition: "topLeft"),
            initialPage: nil
        )

        await model.start()

        XCTAssertEqual(model.visiblePage, 3)
        await model.stop()
    }
}

private actor ReaderUITestNetwork: ReaderPageNetwork {
    let pageCount: Int

    init(pageCount: Int) {
        self.pageCount = pageCount
    }

    func fetchTokenPage(gallery: Gallery, previewPage: Int) -> ReaderTokenPage {
        ReaderTokenPage(
            pageCount: pageCount,
            previewPageCount: 1,
            previewPerPage: pageCount,
            pageTokens: Dictionary(uniqueKeysWithValues: (0..<pageCount).map {
                ($0, "token-\($0)")
            })
        )
    }

    func resolvePage(
        gallery: Gallery,
        index: Int,
        pageToken: String,
        previousPageToken: String?,
        showKey: String?,
        forceHTML: Bool,
        prefersOriginal: Bool
    ) -> ReaderResolvedPage {
        ReaderResolvedPage(
            imageURL: "https://images.example/\(index).jpg",
            refererURL: "https://e-hentai.org/s/\(pageToken)/42-\(index + 1)",
            showKey: showKey ?? "show-key"
        )
    }

    func downloadPage(
        _ page: ReaderResolvedPage,
        progress: @escaping @Sendable (ReaderDownloadProgress) async -> Void
    ) async -> ReaderPagePayload {
        await progress(ReaderDownloadProgress(receivedBytes: 8, totalBytes: 8))
        return ReaderPagePayload(
            data: Data([0xFF, 0xD8, 0xFF, 0x01, 0x02, 0x03, 0xFF, 0xD9]),
            contentType: "image/jpeg",
            fileExtension: "jpg"
        )
    }
}

private actor ReaderUITestPageStore: ReaderPageStore {
    private var pages: [Int: ReaderPageContent] = [:]

    func loadPage(gallery: Gallery, index: Int) -> ReaderPageContent? {
        pages[index]
    }

    func storePage(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload
    ) -> ReaderPageContent {
        let content = ReaderPageContent(
            data: payload.data,
            contentType: payload.contentType,
            fileExtension: payload.fileExtension,
            origin: .cache
        )
        pages[index] = content
        return content
    }

    func removePage(gallery: Gallery, index: Int) {
        pages[index] = nil
    }
}

private actor ReaderUITestProgressStore: ReaderProgressStore {
    private var stored: SpiderInfo?

    init(stored: SpiderInfo? = nil) {
        self.stored = stored
    }

    func loadProgress(gallery: Gallery) -> SpiderInfo? {
        stored
    }

    func saveProgress(_ progress: SpiderInfo, gallery: Gallery) {
        stored = progress
    }

    func value() -> SpiderInfo? {
        stored
    }
}

private actor ReaderUIProgressRecorder {
    private var pages: [Int] = []

    func append(_ page: Int) {
        pages.append(page)
    }

    func last() -> Int? {
        pages.last
    }
}
