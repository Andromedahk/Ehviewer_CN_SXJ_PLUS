import Foundation
import Domain
import XCTest
@testable import ReaderCore

final class ReaderCoreTests: XCTestCase {
    func testReaderPipelineCanBePrepared() async {
        let pipeline = ReaderPipeline()
        await pipeline.prepare()
        XCTAssertEqual(ReaderCoreModule.name, "ReaderCore")
    }

    func testImageIODecoderReadsMetadataAndProducesCGImage() throws {
        let data = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Zl9sAAAAASUVORK5CYII="
        ))

        let metadata = try ReaderImageDecoder.metadata(for: data)
        let image = try ReaderImageDecoder.decode(data, maximumPixelDimension: 32)

        XCTAssertEqual(metadata.pixelWidth, 1)
        XCTAssertEqual(metadata.pixelHeight, 1)
        XCTAssertEqual(metadata.frameCount, 1)
        XCTAssertEqual(image.width, 1)
        XCTAssertEqual(image.height, 1)
    }

    func testArchiveReaderRecognizesSupportedExtensionsCaseInsensitively() {
        XCTAssertEqual(ArchiveReader.format(for: URL(fileURLWithPath: "/tmp/book.ZIP")), .zip)
        XCTAssertEqual(ArchiveReader.format(for: URL(fileURLWithPath: "/tmp/book.cbz")), .cbz)
        XCTAssertEqual(ArchiveReader.format(for: URL(fileURLWithPath: "/tmp/book.RAR")), .rar)
        XCTAssertEqual(ArchiveReader.format(for: URL(fileURLWithPath: "/tmp/book.cbr")), .cbr)
        XCTAssertEqual(ArchiveReader.format(for: URL(fileURLWithPath: "/tmp/book.7Z")), .sevenZip)
        XCTAssertNil(ArchiveReader.format(for: URL(fileURLWithPath: "/tmp/book.pdf")))
    }

    func testArchiveReaderCopiesIntoManagedDirectoryWithUniqueName() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("EhViewerArchiveReader-\(UUID().uuidString)", isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("managed", isDirectory: true)
        try fileManager.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let source = sourceDirectory.appendingPathComponent("sample.cbz")
        try Data("archive".utf8).write(to: source)
        let first = try ArchiveReader.importDocument(
            from: source,
            destinationDirectory: destinationDirectory,
            fileManager: fileManager
        )
        let second = try ArchiveReader.importDocument(
            from: source,
            destinationDirectory: destinationDirectory,
            fileManager: fileManager
        )

        XCTAssertEqual(first.format, .cbz)
        XCTAssertEqual(second.fileName, "sample 2.cbz")
        XCTAssertEqual(try Data(contentsOf: second.url), Data("archive".utf8))
    }

    func testArchiveReaderRecognizesAndCopiesImageDirectory() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("EhViewerDirectoryReader-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Comic", isDirectory: true)
        let destination = root.appendingPathComponent("managed", isDirectory: true)
        try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0x00]).write(to: source.appendingPathComponent("1.jpg"))
        defer { try? fileManager.removeItem(at: root) }

        let inspected = try ArchiveReader.inspect(source, fileManager: fileManager)
        let imported = try ArchiveReader.importDocument(
            from: source,
            destinationDirectory: destination,
            fileManager: fileManager
        )

        XCTAssertEqual(inspected.format, .directory)
        XCTAssertEqual(imported.format, .directory)
        XCTAssertTrue(fileManager.fileExists(
            atPath: imported.url.appendingPathComponent("1.jpg").path
        ))
    }

    func testSessionBootstrapsTokensAndUsesCachedPageWithoutNetworkDownload() async throws {
        let gallery = makeGallery(pageCount: 3)
        let network = TestReaderNetwork(pageCount: 3)
        let cached = ReaderPageContent(
            data: jpegData(1),
            contentType: "image/jpeg",
            fileExtension: "jpg",
            origin: .downloadDirectory
        )
        let pageStore = TestReaderPageStore(pages: [1: cached])
        let progressStore = TestReaderProgressStore()
        let session = ReaderSession(
            gallery: gallery,
            network: network,
            pageStore: pageStore,
            progressStore: progressStore
        )

        let started = try await session.start()
        let result = try await session.requestPage(1)
        let counts = await network.counts()

        XCTAssertEqual(started.pageCount, 3)
        guard case let .ready(content) = result else {
            return XCTFail("Expected cached page")
        }
        XCTAssertEqual(content.origin, .downloadDirectory)
        XCTAssertEqual(counts.tokenPages, 1)
        XCTAssertEqual(counts.resolutions, 0)
        XCTAssertEqual(counts.downloads, 0)
    }

    func testSessionPublishesDownloadProgressAndStoresCompletedPage() async throws {
        // Leave the intermediate progress state observable before the bufferingNewest(1) stream
        // is replaced by the completion snapshot.
        let network = TestReaderNetwork(pageCount: 2, downloadDelay: .milliseconds(20))
        let pageStore = TestReaderPageStore()
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 2),
            network: network,
            pageStore: pageStore,
            progressStore: TestReaderProgressStore(),
            configuration: ReaderSessionConfiguration(pageRequestAttempts: 1)
        )
        _ = try await session.start()
        let updates = await session.updates()
        let observedProgress = Task { () -> Bool in
            for await snapshot in updates {
                guard snapshot.states.indices.contains(0),
                      case let .loading(.downloading, progress?) = snapshot.states[0] else {
                    continue
                }
                if progress.receivedBytes == 4 { return true }
            }
            return false
        }

        let result = try await session.requestPage(0)
        let sawProgress = await observedProgress.value
        let stored = await pageStore.page(at: 0)

        XCTAssertTrue(sawProgress)
        XCTAssertNotNil(stored)
        guard case let .ready(content) = result else {
            return XCTFail("Expected downloaded page")
        }
        XCTAssertEqual(content.origin, .cache)
    }

    func testFailedPageRequiresExplicitRetryAndThenSucceeds() async throws {
        let network = TestReaderNetwork(pageCount: 2, downloadFailureBudget: [0: 1])
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 2),
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: TestReaderProgressStore(),
            configuration: ReaderSessionConfiguration(pageRequestAttempts: 1)
        )

        let first = try await session.requestPage(0)
        guard case let .failed(error, attemptCount) = first else {
            return XCTFail("Expected first request to fail")
        }
        XCTAssertEqual(error, .network(.connectionLost))
        XCTAssertEqual(attemptCount, 1)

        let retried = try await session.retryPage(0)
        guard case .ready = retried else {
            return XCTFail("Expected explicit retry to succeed")
        }
        let counts = await network.counts()
        XCTAssertEqual(counts.downloads, 2)
    }

    func testCancellationInvalidatesInFlightCompletion() async throws {
        let network = TestReaderNetwork(pageCount: 2, downloadDelay: .seconds(10))
        let pageStore = TestReaderPageStore()
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 2),
            network: network,
            pageStore: pageStore,
            progressStore: TestReaderProgressStore()
        )

        let request = Task { try await session.requestPage(0) }
        var reachedDownload = false
        for _ in 0..<200 {
            if case .loading(.downloading, _) = try await session.state(for: 0) {
                reachedDownload = true
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(reachedDownload)
        await session.cancelPage(0)
        let result = try await request.value
        let stored = await pageStore.page(at: 0)

        XCTAssertEqual(result, .cancelled)
        XCTAssertNil(stored)
    }

    func testCurrentPageChangePersistsProgressAndPrefetchesInReadingDirection() async throws {
        let network = TestReaderNetwork(pageCount: 5)
        let pageStore = TestReaderPageStore()
        let progressStore = TestReaderProgressStore()
        let gallery = makeGallery(pageCount: 5)
        let configuration = ReaderSessionConfiguration(
            prefetchPageCount: 2,
            prefetchBehindCount: 1,
            pageRequestAttempts: 1
        )
        let session = ReaderSession(
            gallery: gallery,
            network: network,
            pageStore: pageStore,
            progressStore: progressStore,
            configuration: configuration
        )

        try await session.currentPageChanged(to: 2)
        var prefetched = false
        for _ in 0..<300 {
            let indexes = await pageStore.indexes()
            if Set([1, 2, 3, 4]).isSubset(of: Set(indexes)) {
                prefetched = true
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(prefetched)
        let saved = await progressStore.value()
        XCTAssertEqual(saved?.startPage, 2)

        let restoredSession = ReaderSession(
            gallery: gallery,
            network: network,
            pageStore: pageStore,
            progressStore: progressStore,
            configuration: configuration
        )
        let restored = try await restoredSession.start()
        XCTAssertEqual(restored.currentPage, 2)
    }

    func testLegacyProgressWithoutPreviewPageSizeLearnsItBeforeFetchingDistantToken() async throws {
        let gallery = makeGallery(pageCount: 5)
        var legacyProgress = SpiderInfo(gid: gallery.gid, token: gallery.token)
        legacyProgress.pages = 5
        legacyProgress.previewPages = 3
        legacyProgress.previewPerPage = -1
        let progressStore = TestReaderProgressStore(progress: legacyProgress)
        let network = TestReaderNetwork(pageCount: 5, tokenPageSize: 2)
        let session = ReaderSession(
            gallery: gallery,
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: progressStore,
            configuration: ReaderSessionConfiguration(pageRequestAttempts: 1)
        )

        guard case .ready = try await session.requestPage(4) else {
            return XCTFail("Expected distant page after learning preview page size")
        }
        let requestedTokenPages = await network.requestedTokenPages()
        XCTAssertEqual(requestedTokenPages, [0, 2, 1])
    }

    func testKeyMismatchClearsShowKeyAndFallsBackToHTML() async throws {
        let network = TestReaderNetwork(pageCount: 3, keyMismatchIndexes: [1])
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 3),
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: TestReaderProgressStore(),
            configuration: ReaderSessionConfiguration(pageRequestAttempts: 2)
        )

        guard case .ready = try await session.requestPage(0) else {
            return XCTFail("Expected first HTML page")
        }
        guard case .ready = try await session.requestPage(1) else {
            return XCTFail("Expected HTML fallback after key mismatch")
        }
        let requests = await network.resolutionRequests()
        let pageOneRequests = requests.filter { $0.index == 1 }
        XCTAssertEqual(pageOneRequests.count, 2)
        XCTAssertFalse(pageOneRequests[0].forceHTML)
        XCTAssertTrue(pageOneRequests[1].forceHTML)
    }

    func testInvalidDownloadedPayloadBecomesTypedPageFailure() async throws {
        let network = TestReaderNetwork(
            pageCount: 1,
            payloads: [0: ReaderPagePayload(data: Data("plain text error".utf8))]
        )
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 1),
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: TestReaderProgressStore(),
            configuration: ReaderSessionConfiguration(pageRequestAttempts: 1)
        )

        let result = try await session.requestPage(0)
        guard case let .failed(error, _) = result else {
            return XCTFail("Expected invalid image failure")
        }
        XCTAssertEqual(error, .file(.invalidFormat))
    }

    func testImageQuotaFailureDoesNotBusyRetry() async throws {
        let network = TestReaderNetwork(pageCount: 1, quotaFailureIndexes: [0])
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 1),
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: TestReaderProgressStore(),
            configuration: ReaderSessionConfiguration(pageRequestAttempts: 3)
        )

        let result = try await session.requestPage(0)
        guard case let .failed(error, _) = result else {
            return XCTFail("Expected quota failure")
        }
        XCTAssertEqual(error, .quotaExceeded)
        let counts = await network.counts()
        XCTAssertEqual(counts.downloads, 1)
    }

    func testSessionRestoresDownloadProgressAndReadsFormalPageWithoutNetwork() async throws {
        let gallery = makeGallery(pageCount: 2)
        var restored = SpiderInfo(gid: gallery.gid, token: gallery.token)
        restored.pages = 2
        restored.previewPages = 1
        restored.previewPerPage = 2
        restored.startPage = 1
        let formal = ReaderPageContent(
            data: jpegData(0x41),
            contentType: "image/jpeg",
            fileExtension: "jpg",
            origin: .downloadDirectory
        )
        let synchronizer = ReaderDownloadSynchronizerStub(
            pages: [1: formal],
            restoredProgress: restored
        )
        let network = TestReaderNetwork(pageCount: 2)
        let progressStore = TestReaderProgressStore()
        let session = ReaderSession(
            gallery: gallery,
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: progressStore,
            downloadSynchronizer: synchronizer,
            configuration: ReaderSessionConfiguration(
                pageRequestAttempts: 1,
                synchronizesDownloadsWhileReading: true
            )
        )

        let started = try await session.start()
        let result = try await session.requestPage(1)
        let counts = await network.counts()
        let managedProgress = await progressStore.value()

        XCTAssertEqual(started.currentPage, 1)
        XCTAssertEqual(managedProgress?.startPage, 1)
        XCTAssertEqual(counts.tokenPages, 0)
        XCTAssertEqual(counts.downloads, 0)
        guard case let .ready(content) = result else {
            return XCTFail("Expected formal download page")
        }
        XCTAssertEqual(content, formal)
    }

    func testDownloadedReaderPageIsOfferedToSynchronizerAndUsesFormalResult() async throws {
        let synchronizer = ReaderDownloadSynchronizerStub()
        let network = TestReaderNetwork(pageCount: 1)
        let session = ReaderSession(
            gallery: makeGallery(pageCount: 1),
            network: network,
            pageStore: TestReaderPageStore(),
            progressStore: TestReaderProgressStore(),
            downloadSynchronizer: synchronizer,
            configuration: ReaderSessionConfiguration(
                pageRequestAttempts: 1,
                synchronizesDownloadsWhileReading: true
            )
        )

        let result = try await session.requestPage(0)
        let storedIndexes = await synchronizer.storedPageIndexes()
        let synchronizationFlags = await synchronizer.storeSynchronizationFlags()
        let counts = await network.counts()

        XCTAssertEqual(storedIndexes, [0])
        XCTAssertEqual(synchronizationFlags, [true])
        XCTAssertEqual(counts.downloads, 1)
        guard case let .ready(content) = result else {
            return XCTFail("Expected synchronized page")
        }
        XCTAssertEqual(content.origin, .downloadDirectory)
    }

    private func makeGallery(pageCount: Int) -> Gallery {
        var gallery = Gallery(gid: 42)
        gallery.token = "0123456789"
        gallery.pages = pageCount
        gallery.title = "Reader fixture"
        return gallery
    }

    private func jpegData(_ marker: UInt8) -> Data {
        Data([0xFF, 0xD8, 0xFF, marker, 0x01, 0x02, 0x03, 0xFF, 0xD9])
    }
}

private actor TestReaderNetwork: ReaderPageNetwork {
    struct ResolutionRequest: Sendable {
        let index: Int
        let showKey: String?
        let forceHTML: Bool
    }

    private let pageCount: Int
    private let tokenPageSize: Int
    private var payloads: [Int: ReaderPagePayload]
    private var downloadFailureBudget: [Int: Int]
    private let downloadDelay: Duration?
    private let keyMismatchIndexes: Set<Int>
    private let quotaFailureIndexes: Set<Int>
    private var consumedKeyMismatches: Set<Int> = []
    private var tokenPageCount = 0
    private var tokenPageRequests: [Int] = []
    private var resolveCount = 0
    private var downloadCount = 0
    private var requests: [ResolutionRequest] = []

    init(
        pageCount: Int,
        tokenPageSize: Int? = nil,
        payloads: [Int: ReaderPagePayload] = [:],
        downloadFailureBudget: [Int: Int] = [:],
        downloadDelay: Duration? = nil,
        keyMismatchIndexes: Set<Int> = [],
        quotaFailureIndexes: Set<Int> = []
    ) {
        self.pageCount = pageCount
        self.tokenPageSize = tokenPageSize ?? pageCount
        self.payloads = payloads
        self.downloadFailureBudget = downloadFailureBudget
        self.downloadDelay = downloadDelay
        self.keyMismatchIndexes = keyMismatchIndexes
        self.quotaFailureIndexes = quotaFailureIndexes
    }

    func fetchTokenPage(gallery: Gallery, previewPage: Int) -> ReaderTokenPage {
        tokenPageCount += 1
        tokenPageRequests.append(previewPage)
        let lowerBound = previewPage * tokenPageSize
        let upperBound = min(pageCount, lowerBound + tokenPageSize)
        let indexes = lowerBound < upperBound ? lowerBound..<upperBound : lowerBound..<lowerBound
        return ReaderTokenPage(
            pageCount: pageCount,
            previewPageCount: max(1, (pageCount + tokenPageSize - 1) / tokenPageSize),
            previewPerPage: tokenPageSize,
            pageTokens: Dictionary(uniqueKeysWithValues: indexes.map { ($0, "token-\($0)") })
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
    ) throws -> ReaderResolvedPage {
        resolveCount += 1
        requests.append(ResolutionRequest(index: index, showKey: showKey, forceHTML: forceHTML))
        if keyMismatchIndexes.contains(index),
           showKey != nil,
           !forceHTML,
           !consumedKeyMismatches.contains(index) {
            consumedKeyMismatches.insert(index)
            throw ReaderPageNetworkError.keyMismatch
        }
        return ReaderResolvedPage(
            imageURL: "https://images.example/\(index).jpg",
            refererURL: "https://e-hentai.org/s/\(pageToken)/42-\(index + 1)",
            showKey: showKey == nil || forceHTML ? "show-key" : nil
        )
    }

    func downloadPage(
        _ page: ReaderResolvedPage,
        progress: @escaping @Sendable (ReaderDownloadProgress) async -> Void
    ) async throws -> ReaderPagePayload {
        let index = Int(URL(string: page.imageURL)?.deletingPathExtension().lastPathComponent ?? "") ?? 0
        downloadCount += 1
        await progress(ReaderDownloadProgress(receivedBytes: 4, totalBytes: 8))
        if let downloadDelay {
            try await Task.sleep(for: downloadDelay)
        }
        if let budget = downloadFailureBudget[index], budget > 0 {
            downloadFailureBudget[index] = budget - 1
            throw AppError.network(.connectionLost)
        }
        if quotaFailureIndexes.contains(index) {
            throw ReaderPageNetworkError.imageQuotaExceeded
        }
        await progress(ReaderDownloadProgress(receivedBytes: 8, totalBytes: 8))
        return payloads[index] ?? ReaderPagePayload(
            data: Data([0xFF, 0xD8, 0xFF, UInt8(index), 0x01, 0x02, 0xFF, 0xD9]),
            contentType: "image/jpeg",
            fileExtension: "jpg"
        )
    }

    func counts() -> (tokenPages: Int, resolutions: Int, downloads: Int) {
        (tokenPageCount, resolveCount, downloadCount)
    }

    func resolutionRequests() -> [ResolutionRequest] {
        requests
    }

    func requestedTokenPages() -> [Int] {
        tokenPageRequests
    }
}

private actor TestReaderPageStore: ReaderPageStore {
    private var pages: [Int: ReaderPageContent]

    init(pages: [Int: ReaderPageContent] = [:]) {
        self.pages = pages
    }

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

    func page(at index: Int) -> ReaderPageContent? {
        pages[index]
    }

    func indexes() -> [Int] {
        pages.keys.sorted()
    }
}

private actor TestReaderProgressStore: ReaderProgressStore {
    private var progress: SpiderInfo?

    init(progress: SpiderInfo? = nil) {
        self.progress = progress
    }

    func loadProgress(gallery: Gallery) -> SpiderInfo? {
        progress
    }

    func saveProgress(_ progress: SpiderInfo, gallery: Gallery) {
        self.progress = progress
    }

    func value() -> SpiderInfo? {
        progress
    }
}

private actor ReaderDownloadSynchronizerStub: ReaderDownloadSynchronizing {
    private var pages: [Int: ReaderPageContent]
    private let restoredProgress: SpiderInfo?
    private var storedIndexes: [Int] = []
    private var synchronizationFlags: [Bool] = []
    private var progressUpdates: [SpiderInfo] = []
    private var failures: [Int] = []

    init(
        pages: [Int: ReaderPageContent] = [:],
        restoredProgress: SpiderInfo? = nil
    ) {
        self.pages = pages
        self.restoredProgress = restoredProgress
    }

    func pageForReading(
        gallery: Gallery,
        index: Int,
        synchronizeIfMissing: Bool
    ) -> ReaderPageContent? {
        pages[index]
    }

    func storePageFromReader(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload,
        synchronizeIfMissing: Bool
    ) -> ReaderPageContent? {
        storedIndexes.append(index)
        synchronizationFlags.append(synchronizeIfMissing)
        let content = ReaderPageContent(
            data: payload.data,
            contentType: payload.contentType,
            fileExtension: payload.fileExtension,
            origin: .downloadDirectory
        )
        pages[index] = content
        return content
    }

    func readerPageLoadDidFail(gallery: Gallery, index: Int) {
        failures.append(index)
    }

    func loadReadingProgress(gallery: Gallery) -> SpiderInfo? {
        restoredProgress
    }

    func updateReadingProgress(_ progress: SpiderInfo, gallery: Gallery) {
        progressUpdates.append(progress)
    }

    func readerSessionDidClose(gallery: Gallery) {}

    func storedPageIndexes() -> [Int] { storedIndexes }
    func storeSynchronizationFlags() -> [Bool] { synchronizationFlags }
}
