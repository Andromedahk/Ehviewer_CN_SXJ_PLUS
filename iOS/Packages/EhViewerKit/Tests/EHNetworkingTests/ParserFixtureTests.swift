import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class ParserFixtureTests: XCTestCase {
    func testAndroidGalleryListFixturesAcrossEAndExLayouts() throws {
        let eFixtures = [
            "GalleryListParserTestEMinimal.html",
            "GalleryListParserTestEMinimalPlus.html",
            "GalleryListParserTestEThumbnail.html",
            "GalleryListParserTestEExtended.html",
            "GalleryListParserTestECompat.html"
        ]
        let exFixtures = [
            "GalleryListParserTestExMinimal.html",
            "GalleryListParserTestExMinimalPlus.html",
            "GalleryListParserTestExThumbnail.html",
            "GalleryListParserTestExExtended.html",
            "GalleryListParserTestExCompat.html"
        ]

        for fixture in eFixtures + exFixtures {
            let result = try GalleryListParser.parse(fixtureData(fixture))

            XCTAssertEqual(result.galleries.count, 25, fixture)
            XCTAssertTrue(result.galleries.allSatisfy { $0.gid > 0 }, fixture)
            XCTAssertTrue(result.galleries.allSatisfy { $0.token?.isEmpty == false }, fixture)
            XCTAssertTrue(result.galleries.allSatisfy { $0.title?.isEmpty == false }, fixture)
            XCTAssertTrue(result.galleries.allSatisfy { $0.thumb?.hasPrefix("http") == true }, fixture)
            XCTAssertTrue(result.galleries.allSatisfy { $0.posted?.isEmpty == false }, fixture)
            XCTAssertTrue(result.galleries.allSatisfy { $0.pages > 0 }, fixture)
            XCTAssertTrue(result.pages > 1, fixture)

            if fixture.contains("Thumbnail") {
                XCTAssertTrue(result.galleries.allSatisfy { $0.uploader == nil }, fixture)
            } else {
                XCTAssertTrue(result.galleries.allSatisfy { $0.uploader?.isEmpty == false }, fixture)
            }
        }

        let eMinimal = try GalleryListParser.parse(fixtureData(eFixtures[0]))
        XCTAssertEqual(eMinimal.galleries[0].gid, 1_392_268)
        XCTAssertEqual(eMinimal.galleries[0].token, "7ff56437fa")
        XCTAssertEqual(eMinimal.galleries[0].title, "[NekoNiwa] Stomach-filling Activity")
        XCTAssertEqual(eMinimal.galleries[0].category, 0x100)
        XCTAssertEqual(eMinimal.galleries[0].thumbWidth, 250)
        XCTAssertEqual(eMinimal.galleries[0].thumbHeight, 353)
        XCTAssertEqual(eMinimal.galleries[0].posted, "2019-04-03 10:59")
        XCTAssertEqual(eMinimal.galleries[0].uploader, "maverih345456")
        XCTAssertEqual(eMinimal.galleries[0].pages, 26)
        XCTAssertEqual(eMinimal.galleries[0].rating, 0)
        XCTAssertFalse(eMinimal.galleries[0].rated)
        XCTAssertEqual(eMinimal.galleries[0].favoriteSlot, Gallery.favoriteSlotNotSet)
        XCTAssertEqual(eMinimal.nextPage, 1)
    }

    func testNewGalleryListFixtureParsesCursorNavigationAndResultCount() throws {
        let result = try GalleryListParser.parse(fixtureData("GalleryListParserNew3.html"))

        XCTAssertEqual(result.galleries.count, 25)
        XCTAssertEqual(result.pages, -1)
        XCTAssertEqual(result.nextPage, -1)
        XCTAssertEqual(result.resultCount, "1,000+")
        XCTAssertNotNil(result.nextHref)
        XCTAssertEqual(result.galleries.first?.gid, 2_426_224)
        XCTAssertEqual(result.galleries.first?.rating, 4.5)
        XCTAssertEqual(result.galleries.first?.tgList?.first, "female:milf")
        XCTAssertTrue(result.galleries.first?.tgList?.contains("language:english") == true)
        XCTAssertEqual(result.galleries.first?.simpleLanguage, "EN")
    }

    func testReliabilityPageDriftToleratesExtraMarkupAndFailsWithTypedStructuralError() throws {
        let source = try XCTUnwrap(String(
            data: fixtureData("GalleryListParserNew3.html"),
            encoding: .utf8
        ))
        let wrapped = source.replacingOccurrences(
            of: "<table class=\"itg",
            with: "<aside data-site-revision=\"future\"></aside><table class=\"future-layout itg"
        )
        let tolerantResult = try GalleryListParser.parse(Data(wrapped.utf8))
        XCTAssertEqual(tolerantResult.galleries.count, 25)

        let incompatible = Data("""
            <html><body><main class="future-gallery-list">
            <a href="/g/42/token/"><span>Changed layout</span></a>
            </main></body></html>
            """.utf8)
        XCTAssertThrowsError(try GalleryListParser.parse(incompatible)) { error in
            XCTAssertEqual(
                error as? GalleryParsingError,
                .missingRequiredElement("itg")
            )
        }
    }

    func testFavoritesFixtureParsesCategoriesOrderPaginationAndGalleryRows() throws {
        let result = try FavoritesParser.parse(fixtureData("FavoritesListParser.html"))

        XCTAssertEqual(result.categories.count, 10)
        XCTAssertEqual(result.categories[0], FavoriteCategorySummary(
            slot: 0,
            name: "Favorites 0",
            count: 67
        ))
        XCTAssertEqual(result.categories[1].count, 9)
        XCTAssertEqual(result.order, "f")
        XCTAssertEqual(result.list.galleries.count, 50)
        XCTAssertEqual(result.list.pages, -1)
        XCTAssertEqual(result.list.galleries.first?.favoriteSlot, 0)
    }

    func testHomeFixturesCoverLegacyNewAndNoQuotaLayouts() throws {
        let legacy = try HomeParser.parse(fixtureData("MyHomePage.html"))
        XCTAssertEqual(legacy.used, 4_672)
        XCTAssertEqual(legacy.total, 5_000)
        XCTAssertEqual(legacy.resetCost, 9_344)
        XCTAssertEqual(legacy.fromGalleryVisits, 180_764)
        XCTAssertEqual(legacy.fromTorrentCompletions, 2_516)
        XCTAssertEqual(legacy.fromArchiveDownloads, 55_455)
        XCTAssertEqual(legacy.fromHentaiAtHome, 0)
        XCTAssertEqual(legacy.currentModerationPower, 6)

        let current = try HomeParser.parse(fixtureData("HomePageNew.html"))
        XCTAssertEqual(current.used, 538)
        XCTAssertEqual(current.total, 50_000)
        XCTAssertEqual(current.resetCost, 1_076)
        XCTAssertEqual(current.fromGalleryVisits, 306_261)
        XCTAssertEqual(current.fromTorrentCompletions, 27_176)
        XCTAssertEqual(current.fromArchiveDownloads, 75_999)
        XCTAssertEqual(current.fromHentaiAtHome, 0)
        XCTAssertEqual(current.currentModerationPower, 13)

        let noQuota = try HomeParser.parse(fixtureData("Home.html"))
        XCTAssertEqual(noQuota.used, 0)
        XCTAssertEqual(noQuota.total, 0)
        XCTAssertEqual(noQuota.currentModerationPower, 6)
    }

    func testPopularAndSubscriptionUseTheSharedGalleryFixtureContract() throws {
        let popular = try PopularGalleriesParser.parse(fixtureData("GalleryTopListEX.html"))
        XCTAssertEqual(popular.pages, 1)
        XCTAssertEqual(popular.galleries.count, 50)
        XCTAssertEqual(popular.galleries.first?.gid, 2_054_066)

        let subscriptionData = try fixtureData("GalleryListParserNew3.html")
        let subscription = try SubscriptionGalleriesParser.parse(subscriptionData)
        let canonical = try GalleryListParser.parse(subscriptionData)
        XCTAssertEqual(subscription, canonical)

        let empty = try SubscriptionGalleriesParser.parse(fixtureData("EmptyGalleryList.html"))
        XCTAssertTrue(empty.galleries.isEmpty)
    }

    func testTopListFixtureParsesSevenCategoriesAndFourPeriods() throws {
        let result = try TopListParser.parse(fixtureData("GalleryTopList.html"))

        XCTAssertEqual(result.title, "EHG Toplists")
        XCTAssertEqual(result.lists.map(\.type), TopListType.allCases)
        XCTAssertEqual(result.lists.count, 7)
        for list in result.lists {
            XCTAssertEqual(list.allTime.count, 10, list.type.rawValue)
            XCTAssertEqual(list.pastYear.count, 10, list.type.rawValue)
            XCTAssertEqual(list.pastMonth.count, 10, list.type.rawValue)
            XCTAssertEqual(list.yesterday.count, 10, list.type.rawValue)
        }
        XCTAssertEqual(
            result[.gallery]?.allTime.first?.href,
            "https://e-hentai.org/g/596447/3894f02c20/"
        )
        XCTAssertEqual(result[.gallery]?.allTime.first?.value, "[LemonFont] Shapeshifter Part 1-3")
    }

    func testParserFixtureManifestContainsEveryRegressionSampleUsedHere() throws {
        let manifest = try JSONSerialization.jsonObject(
            with: fixtureData("parser-fixtures.json", subdirectory: "Fixtures")
        ) as? [String: Any]
        XCTAssertEqual(
            manifest?["preservation"] as? String,
            "byte-for-byte copy from Android test resources"
        )
        XCTAssertEqual(
            manifest?["sourceRoot"] as? String,
            "app/src/test/resources/com/hippo/ehviewer/client/parser"
        )
        let files = try XCTUnwrap(manifest?["files"] as? [String])
        let required = [
            "GalleryListParserTestEMinimal.html",
            "GalleryListParserTestEMinimalPlus.html",
            "GalleryListParserTestEThumbnail.html",
            "GalleryListParserTestEExtended.html",
            "GalleryListParserTestECompat.html",
            "GalleryListParserTestExMinimal.html",
            "GalleryListParserTestExMinimalPlus.html",
            "GalleryListParserTestExThumbnail.html",
            "GalleryListParserTestExExtended.html",
            "GalleryListParserTestExCompat.html",
            "FavoritesListParser.html",
            "GalleryListParserNew3.html",
            "GalleryTopList.html",
            "GalleryTopListEX.html",
            "Home.html",
            "HomePageNew.html",
            "MyHomePage.html",
            "EmptyGalleryList.html"
        ]
        for file in required {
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
