import Domain
import XCTest
@testable import Storage

final class StorageTests: XCTestCase {
    func testStorageCoordinatorCanBePrepared() async {
        let coordinator = StorageCoordinator()
        await coordinator.prepareApplicationSupport()
        XCTAssertEqual(StorageModule.name, "Storage")
    }

    func testOrdinarySettingsRoundTripThroughUserDefaults() async {
        let suiteName = "StorageTests.\(UUID().uuidString)"
        let store = UserDefaultsSettingsStore(suiteName: suiteName)
        addTeardownBlock {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }

        let missingBool = await store.bool(forKey: "missing-bool", defaultValue: true)
        let missingInt = await store.integer(forKey: "missing-int", defaultValue: 3)
        let missingString = await store.string(forKey: "missing-string", defaultValue: "fallback")
        XCTAssertEqual(missingBool, true)
        XCTAssertEqual(missingInt, 3)
        XCTAssertEqual(missingString, "fallback")

        await store.set(true, forKey: "enabled")
        await store.set(7, forKey: "count")
        await store.set(1.5, forKey: "ratio")
        await store.set("fixture", forKey: "name")

        let enabled = await store.bool(forKey: "enabled", defaultValue: false)
        let count = await store.integer(forKey: "count", defaultValue: 0)
        let ratio = await store.double(forKey: "ratio", defaultValue: 0)
        let name = await store.string(forKey: "name", defaultValue: nil)
        let containsName = await store.containsValue(forKey: "name")
        XCTAssertEqual(enabled, true)
        XCTAssertEqual(count, 7)
        XCTAssertEqual(ratio, 1.5)
        XCTAssertEqual(name, "fixture")
        XCTAssertTrue(containsName)

        await store.removeValue(forKey: "name")
        let containsNameAfterRemoval = await store.containsValue(forKey: "name")
        XCTAssertFalse(containsNameAfterRemoval)
    }

    func testSecureValuesRoundTripAndDeleteFromKeychain() async throws {
        let store = KeychainStore(service: "StorageTests.\(UUID().uuidString)")
        let cookieKey = SecureStorageKey.cookie(domain: "e-hentai.org", name: "ipb_member_id")
        let passwordKey = SecureStorageKey.smbPassword(profileID: "nas-profile")
        let sensitiveKey = SecureStorageKey.sensitive(name: "session-token")

        addTeardownBlock {
            try? await store.removeValue(for: cookieKey)
            try? await store.removeValue(for: passwordKey)
            try? await store.removeValue(for: sensitiveKey)
        }

        try await store.set("member", for: cookieKey)
        try await store.set("nas-secret", for: passwordKey)
        try await store.set("token", for: sensitiveKey)

        let cookie = try await store.string(for: cookieKey)
        let password = try await store.string(for: passwordKey)
        let token = try await store.string(for: sensitiveKey)
        let containsPassword = try await store.containsValue(for: passwordKey)
        XCTAssertEqual(cookie, "member")
        XCTAssertEqual(password, "nas-secret")
        XCTAssertEqual(token, "token")
        XCTAssertTrue(containsPassword)

        try await store.removeValue(for: passwordKey)
        let passwordAfterRemoval = try await store.string(for: passwordKey)
        XCTAssertNil(passwordAfterRemoval)
    }

    func testGalleryResourcePathNormalizesSeparatorsAndRejectsTraversal() throws {
        XCTAssertEqual(try GalleryResourcePath("chapter\\001.jpg").value, "chapter/001.jpg")
        XCTAssertEqual(try GalleryResourcePath("./chapter//002.jpg").value, "chapter/002.jpg")
        XCTAssertThrowsError(try GalleryResourcePath("../secret"))
        XCTAssertThrowsError(try GalleryResourcePath("/absolute/file"))
        XCTAssertThrowsError(try GalleryResourcePath(""))

        let maliciousJSON = Data(#"{"value":"../secret"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(GalleryResourcePath.self, from: maliciousJSON))
        let invalidRangeJSON = Data(#"{"offset":-1,"length":10}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(GalleryResourceReadRange.self, from: invalidRangeJSON))
    }

    func testDirectoryReaderSeparatesNamespacesSortsNaturallyAndReadsRanges() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let roots = GalleryDirectoryRoots(partitionedRoot: root)
        try createDirectories(roots)
        try Data("ten".utf8).write(to: roots.originals.appendingPathComponent("10.jpg"))
        try Data("two".utf8).write(to: roots.originals.appendingPathComponent("2.jpg"))
        try Data("thumb".utf8).write(to: roots.thumbnails.appendingPathComponent("2.jpg"))
        try Data("metadata".utf8).write(to: roots.metadata.appendingPathComponent("gallery.ehviewer"))

        let reader = DownloadDirectoryGalleryStorageReader(identifier: "42", roots: roots)
        let originals = try await reader.list(in: .original)
        let thumbnails = try await reader.list(in: .thumbnail)
        let metadata = try await reader.list(in: .metadata)

        XCTAssertEqual(originals.map(\.locator.path.value), ["2.jpg", "10.jpg"])
        XCTAssertEqual(thumbnails.map(\.locator.path.value), ["2.jpg"])
        XCTAssertEqual(metadata.map(\.locator.path.value), ["gallery.ehviewer"])
        XCTAssertEqual(originals.first?.contentType, "image/jpeg")

        let locator = GalleryResourceLocator(namespace: .original, path: try GalleryResourcePath("10.jpg"))
        let range = try GalleryResourceReadRange(offset: 1, length: 2)
        let rangedData = try await reader.read(locator, range: range)
        let descriptor = try await reader.descriptor(for: locator)
        XCTAssertEqual(rangedData, Data("en".utf8))
        XCTAssertEqual(descriptor?.byteCount, 3)
    }

    func testUnifiedStorageRoutesSourcesAndSplitReaderKeepsResourceKindsIndependent() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let originalRoots = GalleryDirectoryRoots(partitionedRoot: root.appendingPathComponent("remote"))
        let cacheRoots = GalleryDirectoryRoots(partitionedRoot: root.appendingPathComponent("cache"))
        let metadataRoots = GalleryDirectoryRoots(partitionedRoot: root.appendingPathComponent("managed"))
        try createDirectories(originalRoots)
        try createDirectories(cacheRoots)
        try createDirectories(metadataRoots)
        try Data("original".utf8).write(to: originalRoots.originals.appendingPathComponent("1.jpg"))
        try Data("thumbnail".utf8).write(to: cacheRoots.thumbnails.appendingPathComponent("1.jpg"))
        try Data("metadata".utf8).write(to: metadataRoots.metadata.appendingPathComponent("gallery.ehviewer"))

        let originalReader = LocalDirectoryGalleryStorageReader(identifier: "originals", roots: originalRoots)
        let thumbnailReader = CacheGalleryStorageReader(identifier: "thumbs", roots: cacheRoots)
        let metadataReader = LocalDirectoryGalleryStorageReader(identifier: "metadata", roots: metadataRoots)
        let logicalSource = GalleryStorageSource(kind: .downloadDirectory, identifier: "gallery-42")
        let split = SplitGalleryStorageReader(
            source: logicalSource,
            originals: originalReader,
            thumbnails: thumbnailReader,
            metadata: metadataReader
        )
        let storage = UnifiedGalleryStorage(readers: [split])

        let original = GalleryResourceLocator(namespace: .original, path: try GalleryResourcePath("1.jpg"))
        let thumbnail = GalleryResourceLocator(namespace: .thumbnail, path: try GalleryResourcePath("1.jpg"))
        let metadata = GalleryResourceLocator(
            namespace: .metadata,
            path: try GalleryResourcePath("gallery.ehviewer")
        )
        let originalData = try await storage.read(original, from: logicalSource, range: nil)
        let thumbnailData = try await storage.read(thumbnail, from: logicalSource, range: nil)
        let metadataData = try await storage.read(metadata, from: logicalSource, range: nil)
        XCTAssertEqual(originalData, Data("original".utf8))
        XCTAssertEqual(thumbnailData, Data("thumbnail".utf8))
        XCTAssertEqual(metadataData, Data("metadata".utf8))
    }

    func testSMBReaderMapsNamespaceRootsAndRestoresRelativePaths() async throws {
        let transport = InMemorySMBTransport(files: [
            "library/originals/2.jpg": Data("page".utf8),
            "library/thumbnails/2.jpg": Data("thumb".utf8),
            "library/metadata/gallery.ehviewer": Data("meta".utf8)
        ])
        let roots = try SMBResourceRoots(
            originals: "library/originals",
            thumbnails: "library/thumbnails",
            metadata: "library/metadata"
        )
        let reader = SMBGalleryStorageReader(profileID: "nas", transport: transport, roots: roots)

        let originals = try await reader.list(in: .original)
        XCTAssertEqual(originals.map(\.locator.path.value), ["2.jpg"])
        let locator = GalleryResourceLocator(namespace: .metadata, path: try GalleryResourcePath("gallery.ehviewer"))
        let metadata = try await reader.read(locator, range: nil)
        XCTAssertEqual(metadata, Data("meta".utf8))
        XCTAssertEqual(reader.source, GalleryStorageSource(kind: .smb, identifier: "nas"))
    }

    func testFileProviderSMBTransportReadsSelectedDirectoryWithoutPersistentLease() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let originalsDirectory = root.appendingPathComponent("originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originalsDirectory, withIntermediateDirectories: true)
        try Data("file-provider".utf8).write(to: originalsDirectory.appendingPathComponent("1.jpg"))

        let transport = FileProviderSMBTransport(rootURL: root, requiresSecurityScopedAccess: false)
        let reader = SMBGalleryStorageReader(
            profileID: "files-smb",
            transport: transport,
            roots: try SMBResourceRoots()
        )
        let locator = GalleryResourceLocator(namespace: .original, path: try GalleryResourcePath("1.jpg"))
        let page = try await reader.read(locator, range: nil)
        let originals = try await reader.list(in: .original)
        XCTAssertEqual(page, Data("file-provider".utf8))
        XCTAssertEqual(originals.map(\.locator.path.value), ["1.jpg"])
    }

    func testZIPArchiveSeparatesOriginalThumbnailMetadataAndInflatesEntries() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let archiveURL = root.appendingPathComponent("gallery.cbz")
        try makeZIPFixture().write(to: archiveURL)

        let container = try ZIPArchiveContainer(url: archiveURL)
        let reader = ArchiveGalleryStorageReader(
            identifier: "gallery.cbz",
            container: container,
            layout: try ArchiveResourceLayout()
        )

        let originals = try await reader.list(in: .original)
        let thumbnails = try await reader.list(in: .thumbnail)
        let metadataEntries = try await reader.list(in: .metadata)
        XCTAssertEqual(originals.map(\.locator.path.value), ["2.jpg", "10.jpg"])
        XCTAssertEqual(thumbnails.map(\.locator.path.value), ["2.jpg"])
        XCTAssertEqual(metadataEntries.map(\.locator.path.value), ["gallery.ehviewer"])

        let original = GalleryResourceLocator(namespace: .original, path: try GalleryResourcePath("2.jpg"))
        let metadata = GalleryResourceLocator(
            namespace: .metadata,
            path: try GalleryResourcePath("gallery.ehviewer")
        )
        let originalData = try await reader.read(original, range: nil)
        let metadataData = try await reader.read(metadata, range: nil)
        XCTAssertEqual(originalData, Data("page-two".utf8))
        XCTAssertEqual(metadataData, Data(#"{"gid":1}"#.utf8))
    }

    func testZIPArchiveRejectsEntryWhosePayloadNoLongerMatchesCRC() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var damaged = makeZIPFixture()
        let payload = Data("page-ten".utf8)
        let range = try XCTUnwrap(damaged.range(of: payload))
        damaged[range.lowerBound] ^= 0x01
        let archiveURL = root.appendingPathComponent("damaged.cbz")
        try damaged.write(to: archiveURL)
        let container = try ZIPArchiveContainer(url: archiveURL)

        do {
            _ = try await container.readEntry(at: "originals/10.jpg")
            XCTFail("Expected CRC failure")
        } catch let error as AppError {
            XCTAssertEqual(error, .file(.invalidFormat))
        }
    }

    func testDiskReaderStoresPagesAndAndroidCompatibleProgressSeparately() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let pageStore = try DiskReaderPageStore(rootURL: root.appendingPathComponent("pages"))
        let progressStore = try DiskReaderProgressStore(rootURL: root.appendingPathComponent("metadata"))
        var gallery = Gallery(gid: 42)
        gallery.token = "0123456789"
        gallery.pages = 3
        let image = Data([0xFF, 0xD8, 0xFF, 0x01, 0xFF, 0xD9])

        let stored = try await pageStore.storePage(
            gallery: gallery,
            index: 1,
            payload: ReaderPagePayload(data: image, contentType: "image/jpeg")
        )
        let loaded = try await pageStore.loadPage(gallery: gallery, index: 1)
        XCTAssertEqual(stored.origin, .cache)
        XCTAssertEqual(loaded?.data, image)
        XCTAssertEqual(loaded?.fileExtension, "jpg")

        var progress = SpiderInfo(gid: gallery.gid, token: gallery.token)
        progress.startPage = 1
        progress.pages = 3
        progress.previewPages = 1
        progress.previewPerPage = 3
        progress.pageTokens = [0: "token-0", 1: "token-1"]
        try await progressStore.saveProgress(progress, gallery: gallery)
        let restoredProgress = try await progressStore.loadProgress(gallery: gallery)
        XCTAssertEqual(restoredProgress, progress)

        try await pageStore.removePage(gallery: gallery, index: 1)
        let removedPage = try await pageStore.loadPage(gallery: gallery, index: 1)
        XCTAssertNil(removedPage)
    }

    func testLayeredReaderStagesSMBPageIntoWritableCache() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let image = Data([0xFF, 0xD8, 0xFF, 0x02, 0xFF, 0xD9])
        let transport = InMemorySMBTransport(files: ["originals/1.jpg": image])
        let smbReader = SMBGalleryStorageReader(
            profileID: "reader-nas",
            transport: transport,
            roots: try SMBResourceRoots()
        )
        let cache = try DiskReaderPageStore(rootURL: root.appendingPathComponent("cache"))
        let layered = LayeredReaderPageStore(
            cache: cache,
            sources: [LayeredReaderPageSource(reader: smbReader, origin: .smb)]
        )
        var gallery = Gallery(gid: 42)
        gallery.token = "0123456789"
        gallery.pages = 1

        let remote = try await layered.loadPage(gallery: gallery, index: 0)
        let cached = try await layered.loadPage(gallery: gallery, index: 0)
        XCTAssertEqual(remote?.origin, .smb)
        XCTAssertEqual(cached?.origin, .cache)
        XCTAssertEqual(cached?.data, image)
    }

    func testLayeredProgressRestoresSMBMetadataIntoManagedStorage() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var gallery = Gallery(gid: 42)
        gallery.token = "0123456789"
        gallery.pages = 3
        var progress = SpiderInfo(gid: gallery.gid, token: gallery.token)
        progress.startPage = 2
        progress.pages = 3
        progress.previewPages = 1
        progress.previewPerPage = 3
        progress.pageTokens = [2: "token-2"]
        let metadata = Data(try progress.serialized().utf8)
        let transport = InMemorySMBTransport(files: ["metadata/gallery.ehviewer": metadata])
        let smbReader = SMBGalleryStorageReader(
            profileID: "progress-nas",
            transport: transport,
            roots: try SMBResourceRoots()
        )
        let managed = try DiskReaderProgressStore(rootURL: root.appendingPathComponent("metadata"))
        let layered = LayeredReaderProgressStore(managed: managed, sources: [smbReader])

        let restored = try await layered.loadProgress(gallery: gallery)
        let staged = try await managed.loadProgress(gallery: gallery)
        XCTAssertEqual(restored, progress)
        XCTAssertEqual(staged, progress)
    }

    func testManagedLocalDirectoryUsesNaturalPageOrderAndIgnoresReservedResources() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let comic = root.appendingPathComponent("Comic", isDirectory: true)
        let nested = comic.appendingPathComponent("chapter", isDirectory: true)
        let thumbnails = comic.appendingPathComponent("thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        try jpegData(marker: 10).write(to: nested.appendingPathComponent("10.jpg"))
        try jpegData(marker: 2).write(to: nested.appendingPathComponent("2.jpg"))
        try jpegData(marker: 1).write(to: thumbnails.appendingPathComponent("1.jpg"))
        try Data("ignore".utf8).write(to: comic.appendingPathComponent("notes.txt"))

        let storage = try ManagedLocalGalleryStorage(rootURL: root)
        let documents = await storage.documents()
        let document = try XCTUnwrap(documents.first)
        let bridge = try await storage.makePageBridge(for: document, validatesFirstPage: true)
        let first = try await bridge.readPage(at: 0)
        let second = try await bridge.readPage(at: 1)

        XCTAssertEqual(document.format, .directory)
        XCTAssertEqual(bridge.pageCount, 2)
        XCTAssertEqual(first.data, jpegData(marker: 2))
        XCTAssertEqual(second.data, jpegData(marker: 10))
    }

    func testManagedImportCopiesDirectoryUniquelyAndRejectsCorruptArchiveWithoutResidue() async throws {
        let workspace = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
        let managed = workspace.appendingPathComponent("managed", isDirectory: true)
        let source = workspace.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try jpegData(marker: 1).write(to: source.appendingPathComponent("1.jpg"))
        let storage = try ManagedLocalGalleryStorage(rootURL: managed)

        let first = try await storage.importDocument(from: source)
        let second = try await storage.importDocument(from: source)
        XCTAssertEqual(first.fileName, "source")
        XCTAssertEqual(second.fileName, "source 2")
        let importedNames = await storage.documents().map(\.fileName)
        XCTAssertEqual(importedNames, ["source", "source 2"])

        let corrupt = workspace.appendingPathComponent("broken.cbz")
        try Data("not a zip".utf8).write(to: corrupt)
        do {
            _ = try await storage.importDocument(from: corrupt)
            XCTFail("Expected corrupt archive rejection")
        } catch let error as AppError {
            XCTAssertEqual(error, .file(.corrupt))
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: managed.appendingPathComponent("broken.cbz").path
        ))
    }

    func testLibArchiveBackendReadsRARAndSevenZipPayloads() async throws {
        let root = try makeTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        // Small RAR4 fixture from libarchive's public test suite (covered by its COPYING notice).
        let rarBase64 = "UmFyIRoHAM+QcwAADQAAAAAAAACEUnQgkDIAFAAAABQAAAADQqLIvrd22j4UMAgApIEAAHRlc3QudHh0gAi3dto+t3baPnRlc3QgdGV4dCBkb2N1bWVudA0KnS90IJAyAAgAAAAIAAAAA3tEybbRTNg+FDAIAP+hAAB0ZXN0bGlua8AI0UzYPlBf2j50ZXN0LnR4dM3gdCCQOgAUAAAAFAAAAANCosi+Y3faPhQwEACkgQAAdGVzdGRpclx0ZXN0LnR4dMDMY3faPmN32j50ZXN0IHRleHQgZG9jdW1lbnQNCqHIdOCQMQAAAAAAAAAAAAMAAAAAY3faPhQwBwDtQQAAdGVzdGRpcsDMY3faPmR32j7m53TgkDYAAAAAAAAAAAADAAAAAJ2r1T4UMAwA7UEAAHRlc3RlbXB0eWRpcoDMnavVPsVd2j7EPXsAQAcA"
        let rarURL = root.appendingPathComponent("sample.rar")
        try XCTUnwrap(Data(base64Encoded: rarBase64)).write(to: rarURL)
        let rar = try LibArchiveContainer(url: rarURL)
        let rarEntries = await rar.entries()
        let rarPayload = try await rar.readEntry(at: "test.txt")
        XCTAssertTrue(rarEntries.contains { $0.path == "test.txt" })
        XCTAssertEqual(rarPayload, Data("test text document\r\n".utf8))

        let source = root.appendingPathComponent("seven-source", isDirectory: true)
        let sevenURL = root.appendingPathComponent("sample.7z")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try jpegData(marker: 7).write(to: source.appendingPathComponent("7.jpg"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = ["-cf", sevenURL.path, "--format=7zip", "-C", source.path, "."]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let seven = try SevenZipArchiveContainer(url: sevenURL)
        let sevenEntries = await seven.entries()
        let imagePath = try XCTUnwrap(sevenEntries.first { $0.path.hasSuffix("7.jpg") }?.path)
        let sevenPayload = try await seven.readEntry(at: imagePath)
        XCTAssertEqual(sevenPayload, jpegData(marker: 7))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("EhViewerStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func createDirectories(_ roots: GalleryDirectoryRoots) throws {
        try FileManager.default.createDirectory(at: roots.originals, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roots.thumbnails, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roots.metadata, withIntermediateDirectories: true)
    }

    private func jpegData(marker: UInt8) -> Data {
        Data([0xFF, 0xD8, 0xFF, marker, 0xFF, 0xD9])
    }

    private func makeZIPFixture() -> Data {
        struct FixtureEntry {
            var name: String
            var data: Data
            var compressed: Data
            var method: UInt16
            var checksum: UInt32
        }

        let entries = [
            FixtureEntry(
                name: "originals/2.jpg",
                data: Data("page-two".utf8),
                compressed: Data([0x2B, 0x48, 0x4C, 0x4F, 0xD5, 0x2D, 0x29, 0xCF, 0x07, 0x00]),
                method: 8,
                checksum: 474_213_088
            ),
            FixtureEntry(
                name: "originals/10.jpg",
                data: Data("page-ten".utf8),
                compressed: Data("page-ten".utf8),
                method: 0,
                checksum: 330_345_125
            ),
            FixtureEntry(
                name: "thumbnails/2.jpg",
                data: Data("thumb-two".utf8),
                compressed: Data("thumb-two".utf8),
                method: 0,
                checksum: 492_035_787
            ),
            FixtureEntry(
                name: "metadata/gallery.ehviewer",
                data: Data(#"{"gid":1}"#.utf8),
                compressed: Data(#"{"gid":1}"#.utf8),
                method: 0,
                checksum: 3_923_434_553
            )
        ]

        var archive = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let localOffset = UInt32(archive.count)
            append(UInt32(0x0403_4B50), to: &archive)
            append(UInt16(20), to: &archive)
            append(UInt16(0), to: &archive)
            append(entry.method, to: &archive)
            append(UInt16(0), to: &archive)
            append(UInt16(0), to: &archive)
            append(entry.checksum, to: &archive)
            append(UInt32(entry.compressed.count), to: &archive)
            append(UInt32(entry.data.count), to: &archive)
            append(UInt16(name.count), to: &archive)
            append(UInt16(0), to: &archive)
            archive.append(name)
            archive.append(entry.compressed)

            append(UInt32(0x0201_4B50), to: &central)
            append(UInt16(20), to: &central)
            append(UInt16(20), to: &central)
            append(UInt16(0), to: &central)
            append(entry.method, to: &central)
            append(UInt16(0), to: &central)
            append(UInt16(0), to: &central)
            append(entry.checksum, to: &central)
            append(UInt32(entry.compressed.count), to: &central)
            append(UInt32(entry.data.count), to: &central)
            append(UInt16(name.count), to: &central)
            append(UInt16(0), to: &central)
            append(UInt16(0), to: &central)
            append(UInt16(0), to: &central)
            append(UInt16(0), to: &central)
            append(UInt32(0), to: &central)
            append(localOffset, to: &central)
            central.append(name)
        }

        let centralOffset = UInt32(archive.count)
        archive.append(central)
        append(UInt32(0x0605_4B50), to: &archive)
        append(UInt16(0), to: &archive)
        append(UInt16(0), to: &archive)
        append(UInt16(entries.count), to: &archive)
        append(UInt16(entries.count), to: &archive)
        append(UInt32(central.count), to: &archive)
        append(centralOffset, to: &archive)
        append(UInt16(0), to: &archive)
        return archive
    }

    private func append(_ value: UInt16, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private func append(_ value: UInt32, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
}

private actor InMemorySMBTransport: SMBResourceTransport {
    private let files: [String: Data]

    init(files: [String: Data]) {
        self.files = files
    }

    func listFiles(relativeTo root: String) -> [SMBResourceEntry] {
        let prefix = root.isEmpty ? "" : root + "/"
        return files.compactMap { path, data in
            guard path.hasPrefix(prefix) else { return nil }
            return SMBResourceEntry(
                relativePath: String(path.dropFirst(prefix.count)),
                byteCount: Int64(data.count)
            )
        }
    }

    func fileDescriptor(at relativePath: String) -> SMBResourceEntry? {
        files[relativePath].map {
            SMBResourceEntry(relativePath: relativePath, byteCount: Int64($0.count))
        }
    }

    func readFile(at relativePath: String, range: GalleryResourceReadRange?) throws -> Data {
        guard let data = files[relativePath] else { throw AppError.file(.notFound) }
        guard let range else { return data }
        guard range.offset < data.count else { return Data() }
        let start = Int(range.offset)
        return data.subdata(in: start..<min(data.count, start + range.length))
    }
}
