import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class DetailParserFixtureTests: XCTestCase {
    func testGalleryDetailFixtureParsesMetadataTagsCommentsAndModernPreviews() throws {
        let detail = try GalleryDetailParser.parse(fixtureData("GalleryDetail.html"))

        XCTAssertEqual(detail.gid, 3_101_249)
        XCTAssertEqual(detail.token, "7fb0ea5a0e")
        XCTAssertEqual(detail.apiUid, 4_596_468)
        XCTAssertEqual(detail.apiKey, "71ecdd05c929c7fdcd61")
        XCTAssertEqual(detail.title, "[DMM.com] Flower Knight Girl (event CG) 2022.11～")
        XCTAssertEqual(detail.titleJpn, "[DMM.com] FLOWER KNIGHT GIRL ～X指定～ 2022.11～")
        XCTAssertEqual(detail.thumb, "https://s.exhentai.org/t/c7/8a/c78aece64f667d3484456b98a9bb54890f35c30f-205668-960-640-jpg_250.jpg")
        XCTAssertEqual(detail.category, 0x10)
        XCTAssertEqual(detail.uploader, "longshenadu")
        XCTAssertEqual(detail.posted, "2024-10-25 08:20")
        XCTAssertEqual(detail.parent, "https://exhentai.org/g/3084561/231f9a7b85/")
        XCTAssertEqual(detail.visible, "Yes")
        XCTAssertEqual(detail.language, "Japanese")
        XCTAssertEqual(detail.size, "172.2 MiB")
        XCTAssertEqual(detail.pages, 838)
        XCTAssertEqual(detail.favoriteCount, 2_225)
        XCTAssertEqual(detail.rating, 4.46, accuracy: 0.001)
        XCTAssertEqual(detail.ratingCount, 189)
        XCTAssertFalse(detail.isFavorited)
        XCTAssertEqual(detail.torrentCount, 5)
        XCTAssertEqual(detail.torrentUrl, "https://exhentai.org/gallerytorrents.php?gid=3101249&t=7fb0ea5a0e")
        XCTAssertEqual(detail.archiveUrl, "https://exhentai.org/archiver.php?gid=3101249&token=7fb0ea5a0e")

        XCTAssertEqual(detail.tags.count, 5)
        XCTAssertEqual(detail.tags.first, GalleryTagGroup(
            groupName: "parody",
            tags: ["flower knight girl"]
        ))
        XCTAssertTrue(detail.tags.first(where: { $0.groupName == "artist" })?.tags.contains("asanoha") == true)

        let comments = try XCTUnwrap(detail.comments)
        XCTAssertEqual(comments.comments.count, 28)
        XCTAssertFalse(comments.hasMore)
        XCTAssertEqual(comments.comments[0].id, 0)
        XCTAssertEqual(comments.comments[0].user, "longshenadu")
        XCTAssertTrue(comments.comments[0].comment?.contains("Flower Knight Girl") == true)
        XCTAssertGreaterThan(comments.comments[0].time, 0)
        XCTAssertEqual(comments.comments[1].id, 5_277_323)
        XCTAssertEqual(comments.comments[1].score, -43)
        XCTAssertTrue(comments.comments[1].voteUpAble)
        XCTAssertTrue(comments.comments[1].voteDownAble)

        XCTAssertEqual(detail.previewPages, 42)
        XCTAssertEqual(detail.previewSet.count, 20)
        XCTAssertEqual(detail.previewSet.first?.position, 0)
        XCTAssertEqual(detail.previewSet.first?.clipWidth, 200)
        XCTAssertEqual(detail.previewSet.first?.clipHeight, 133)
        XCTAssertEqual(detail.previewSet.first?.offsetX, 0)
        XCTAssertEqual(detail.previewSet.first?.pageUrl, "https://exhentai.org/s/c78aece64f/3101249-1")
        XCTAssertEqual(detail.previewSet.first?.imageUrl, "https://s.exhentai.org/t/c7/8a/c78aece64f667d3484456b98a9bb54890f35c30f-205668-960-640-jpg_l.jpg")
        XCTAssertEqual(detail.spiderInfoPages, 838)
        XCTAssertEqual(detail.spiderInfoPreviewPages, 42)
        XCTAssertEqual(detail.spiderInfoPreviewSet, detail.previewSet)
    }

    func testLegacyEAndExDetailFixturesParseSpritePreviewsAndNewVersions() throws {
        let eDetail = try GalleryDetailParser.parse(fixtureData("newPage.html"))
        XCTAssertEqual(eDetail.gid, 2_217_617)
        XCTAssertEqual(eDetail.previewPages, 10)
        XCTAssertEqual(eDetail.previewSet.count, 40)
        XCTAssertEqual(eDetail.previewSet[0].clipWidth, 100)
        XCTAssertEqual(eDetail.previewSet[0].clipHeight, 34)
        XCTAssertEqual(eDetail.previewSet[1].offsetX, 100)
        XCTAssertTrue(eDetail.isFavorited)
        XCTAssertEqual(eDetail.favoriteName, "Favorites 0")
        XCTAssertEqual(eDetail.favoriteSlot, 0)
        XCTAssertEqual(eDetail.comments?.comments.count, 52)
        XCTAssertTrue(eDetail.comments?.hasMore == true)
        XCTAssertEqual(eDetail.newVersions?.count, 81)
        XCTAssertEqual(
            eDetail.newVersions?.first?.versionUrl,
            "https://e-hentai.org/g/2218381/63d480f14c/"
        )
        XCTAssertTrue(eDetail.newVersions?.first?.versionName?.contains("added 2022-05-12 04:48") == true)

        let exDetail = try GalleryDetailParser.parse(fixtureData("spiderInfo.html"))
        XCTAssertEqual(exDetail.gid, 2_564_406)
        XCTAssertEqual(exDetail.pages, 8)
        XCTAssertEqual(exDetail.previewPages, 1)
        XCTAssertEqual(exDetail.previewSet.count, 8)
        XCTAssertEqual(exDetail.previewSet.last?.position, 7)
        XCTAssertEqual(exDetail.previewSet.last?.offsetX, 700)
    }

    func testImagePageAndImageAPIPageFixturesMatchAndroidResults() throws {
        let page = try GalleryPageParser.parse(fixtureData("GalleryPageParserTest.html"))
        XCTAssertEqual(page.imageURL, "http://108.6.41.160:2688/h/5c63e9a5810d8d9c873d9e0dfaadc4a0d70a13bf-188862-1280-879-jpg/keystamp=1550291700-145ecbbb10;fileindex=67290651;xres=1280/10.jpg")
        XCTAssertEqual(page.skipHathKey, "26664-430636")
        XCTAssertEqual(page.originImageURL, "https://e-hentai.org/fullimg.php?gid=1363978&page=10&key=qt2hwrx98a4")
        XCTAssertEqual(page.showKey, "ghz0e5m98a4")

        let apiPage = try GalleryPageAPIParser.parse(fixtureData("GalleryPageApiParserTest.json"))
        XCTAssertEqual(apiPage.imageURL, "http://69.30.203.46:60111/h/6047fa2f194742f6fa541ec1f631ec3ab438f960-183117-1280-960-jpg/keystamp=1550291100-c4438f48c8;fileindex=67379169;xres=1280/Valentines_2019_002.jpg")
        XCTAssertEqual(apiPage.skipHathKey, "15151-430636")
        XCTAssertEqual(apiPage.originImageURL, "https://e-hentai.org/fullimg.php?gid=1366222&page=3&key=puxxvyg98a4")
        XCTAssertEqual(apiPage.otherImageURL, "https://e-hentai.org/r/6047fa2f194742f6fa541ec1f631ec3ab438f960-183117-1280-960-jpg/forumtoken/1366222-3/Valentines_2019_002.jpg")
    }

    func testDetailAndImagePageURLParsersUseTheTypicalURLFixture() throws {
        let fixture = try JSONSerialization.jsonObject(
            with: fixtureData("typical-urls.json", subdirectory: "Fixtures")
        ) as? [String: Any]
        let detailURLs = try XCTUnwrap(fixture?["galleryDetail"] as? [String: [String]])
        for value in detailURLs["validStrict", default: []] {
            XCTAssertEqual(
                GalleryDetailURLParser.parse(value),
                GalleryDetailURLResult(gid: 530_350, token: "8b3c7e4a21"),
                value
            )
        }
        for value in detailURLs["validLoose", default: []] {
            XCTAssertEqual(
                GalleryDetailURLParser.parse(value, strict: false),
                GalleryDetailURLResult(gid: 530_350, token: "8b3c7e4a21"),
                value
            )
        }
        for value in detailURLs["invalidStrict", default: []] {
            XCTAssertNil(GalleryDetailURLParser.parse(value), value)
        }
        for value in detailURLs["invalidLoose", default: []] {
            XCTAssertNil(GalleryDetailURLParser.parse(value, strict: false), value)
        }

        let pageURLs = try XCTUnwrap(fixture?["galleryPage"] as? [String: [String]])
        for value in pageURLs["validStrict", default: []] {
            XCTAssertEqual(
                GalleryPageURLParser.parse(value),
                GalleryPageURLResult(gid: 530_350, pageToken: "7b87643838", page: 0),
                value
            )
        }
        for value in pageURLs["validLoose", default: []] {
            XCTAssertEqual(
                GalleryPageURLParser.parse(value, strict: false),
                GalleryPageURLResult(gid: 530_350, pageToken: "7b87643838", page: 0),
                value
            )
        }
        for value in pageURLs["invalidStrict", default: []] {
            XCTAssertNil(GalleryPageURLParser.parse(value), value)
        }
        for value in pageURLs["invalidLoose", default: []] {
            XCTAssertNil(GalleryPageURLParser.parse(value, strict: false), value)
        }
    }

    func testGalleryTokenAPIParserCoversSuccessAndServerErrorShapes() throws {
        let success = Data(#"{"tokenlist":[{"gid":3101249,"token":"7fb0ea5a0e"}]}"#.utf8)
        XCTAssertEqual(try GalleryTokenAPIParser.parse(success), "7fb0ea5a0e")

        let failure = Data(#"{"tokenlist":[{"gid":3101249,"error":"Key missing"}]}"#.utf8)
        XCTAssertThrowsError(try GalleryTokenAPIParser.parse(failure)) { error in
            XCTAssertEqual(error as? GalleryParsingError, .serverMessage("Key missing"))
        }
    }

    func testArchiveFixtureParsesResolutionOptionsAndDownloadForms() throws {
        let data = try fixtureData("ArchiveDownloadDialog.html")
        let options = try ArchiveParser.parse(data)
        XCTAssertEqual(options.parameterOr, "475687-4d0aae5d32a448278ccdf0e8ac7bd32578e76479")
        XCTAssertEqual(options.options.count, 6)
        XCTAssertEqual(options.options.first, ArchiveOption(resolution: "780", name: "780x"))
        XCTAssertEqual(options.options.last, ArchiveOption(resolution: "org", name: "Original"))

        let archiver = try ArchiveParser.parseArchiver(data)
        XCTAssertEqual(archiver.originalCost, "Free!")
        XCTAssertEqual(archiver.originalSize, "18.46 MiB")
        XCTAssertEqual(archiver.originalURL, "https://exhentai.org/archiver.php?gid=2881867&token=b5727f74ec&or=475687-4d0aae5d32a448278ccdf0e8ac7bd32578e76479")
        XCTAssertEqual(archiver.resampleCost, "Free!")
        XCTAssertEqual(archiver.resampleSize, "2.17 MiB")
        XCTAssertEqual(archiver.resampleURL, archiver.originalURL)
        XCTAssertNil(try ArchiveParser.parseArchiverDownloadURL(data))
    }

    func testTorrentFixtureParsesEntriesAndRemovesPrivateParameters() throws {
        let torrents = try TorrentParser.parse(fixtureData("torrentList.html"))

        XCTAssertEqual(torrents.count, 2)
        XCTAssertEqual(torrents[0].posted, "2026-04-26 05:14")
        XCTAssertEqual(torrents[0].url, "https://ehtracker.org/get/3905209/96d5199ddac01181000340a59bb84c218faf0b16.torrent")
        XCTAssertTrue(torrents[0].name.contains("Part 2"))
        XCTAssertEqual(torrents[1].url, "https://ehtracker.org/get/3905209/713846c3ddf05826d4443790a5b6619eae734d71.torrent")
        XCTAssertTrue(torrents[1].name.contains("1280x"))
    }

    func testFixtureManifestContainsEveryDetailRegressionSample() throws {
        let manifest = try JSONSerialization.jsonObject(
            with: fixtureData("parser-fixtures.json", subdirectory: "Fixtures")
        ) as? [String: Any]
        let files = try XCTUnwrap(manifest?["files"] as? [String])
        for file in [
            "GalleryDetail.html", "newPage.html", "spiderInfo.html",
            "GalleryPageParserTest.html", "GalleryPageApiParserTest.json",
            "ArchiveDownloadDialog.html", "torrentList.html"
        ] {
            XCTAssertTrue(files.contains(file), file)
        }
    }

    private func fixtureData(
        _ name: String,
        subdirectory: String = "Fixtures/Parser"
    ) throws -> Data {
        let candidates = [subdirectory, "Resources/\(subdirectory)"]
        for candidate in candidates {
            if let url = Bundle.module.url(
                forResource: name,
                withExtension: nil,
                subdirectory: candidate
            ) {
                return try Data(contentsOf: url)
            }
        }
        throw GalleryParsingError.missingRequiredElement(
            "fixture \(subdirectory)/\(name)"
        )
    }
}
