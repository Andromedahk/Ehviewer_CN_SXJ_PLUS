import Foundation
import XCTest
@testable import Domain

final class DomainTests: XCTestCase {
    func testLoggerExposesExpectedLevels() {
        XCTAssertEqual(LogLevel.allCases.count, 7)
        XCTAssertEqual(DomainModule.name, "Domain")
    }

    func testDownloadIntentIsSendableValue() {
        XCTAssertEqual(DownloadIntent(resourceID: "page-1", priority: 2).priority, 2)
    }

    func testGalleryDecodesSparseAndroidJSONWithSafeDefaults() throws {
        let data = Data(#"{"gid":530350,"title":"Fixture","favoriteSlot":3}"#.utf8)
        let gallery = try JSONDecoder().decode(Gallery.self, from: data)

        XCTAssertEqual(gallery.gid, 530350)
        XCTAssertEqual(gallery.title, "Fixture")
        XCTAssertEqual(gallery.favoriteSlot, 3)
        XCTAssertTrue(gallery.isFavorited)
        XCTAssertEqual(gallery.pages, 0)
        XCTAssertEqual(gallery.rating, 0)
    }

    func testDetailComposesGalleryAndUsesSpiderPageCountWhenAvailable() {
        var gallery = Gallery(gid: 1363978)
        gallery.pages = 8
        var detail = GalleryDetail(gallery: gallery)
        detail.spiderInfoPages = 12

        XCTAssertEqual(detail.gid, 1363978)
        XCTAssertEqual(detail.pageCount, 12)
        detail.gid = 1366222
        XCTAssertEqual(detail.gallery.gid, 1366222)
    }

    func testTagDecodesLegacyBase64Translation() throws {
        let tag = try Tag(encodedContent: "artist\rZml4dHVyZQ==")

        XCTAssertEqual(tag.english, "artist\rZml4dHVyZQ==")
        XCTAssertEqual(tag.chinese, "fixture")
        XCTAssertTrue(tag.involves("artist"))
        XCTAssertTrue(tag.involves("fixture"))
        XCTAssertFalse(tag.involves("missing"))
    }

    func testFavoriteDistinguishesLocalAndCloudPlacement() {
        let gallery = Gallery(gid: 1)
        let local = Favorite(gallery: gallery, scope: .local)
        let cloud = Favorite(gallery: gallery, scope: .cloud, slot: 2, name: "Fixture")
        let absent = Favorite(gallery: gallery, scope: .cloud)

        XCTAssertTrue(local.isFavorited)
        XCTAssertTrue(cloud.isFavorited)
        XCTAssertFalse(absent.isFavorited)
    }

    func testDownloadStatePreservesUnknownWireValues() throws {
        let state = DownloadInfo.State(rawValue: 99)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(DownloadInfo.State.self, from: data)

        XCTAssertEqual(decoded, .unknown(99))
        XCTAssertEqual(decoded.rawValue, 99)
    }

    func testSpiderInfoReadsAndWritesCanonicalVersionTwoFormat() throws {
        let source = """
        VERSION2
        0000000a
        1363978
        fixture-token
        1
        2
        2
        3
        0 page-token-0
        2 page-token-2
        """
        let info = try SpiderInfo(serialized: source)

        XCTAssertEqual(info.version, 2)
        XCTAssertEqual(info.startPage, 10)
        XCTAssertEqual(info.gid, 1363978)
        XCTAssertEqual(info.pageTokens[2], "page-token-2")
        XCTAssertEqual(
            try info.serialized(),
            source + "\n"
        )
    }

    func testSpiderInfoReportsTypedValidationFailure() {
        XCTAssertThrowsError(try SpiderInfo(serialized: "VERSION3\n")) { error in
            XCTAssertEqual(
                error as? DomainModelError,
                DomainModelError.invalidSpiderInfo(.unsupportedVersion)
            )
        }
    }

    func testAppErrorDoesNotRequirePlatformErrorTypes() {
        let error = AppError.network(.timeout)

        XCTAssertEqual(error, .network(.timeout))
    }

    func testGalleryDownloadDirectoryNameUsesGIDTitleAndFilesystemSafeLength() {
        var gallery = Gallery(gid: 42)
        gallery.title = "  A/B:C*D?\"<E>|\u{0001}  "

        let name = GalleryDownloadDirectoryNaming.directoryName(for: gallery)

        XCTAssertEqual(name, "42-ABCDE")
        XCTAssertFalse(name.contains("/"))
        XCTAssertLessThanOrEqual(name.utf8.count, 255)

        gallery.title = String(repeating: "画廊", count: 200)
        XCTAssertLessThanOrEqual(
            GalleryDownloadDirectoryNaming.directoryName(for: gallery).utf8.count,
            255
        )
    }
}
