import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class GalleryListBusinessTests: XCTestCase {
    func testHomeAndSubscriptionURLsUseAndroidCategoryMaskAndPageParameter() throws {
        let query = GalleryListQuery(
            source: .home,
            includedCategoryMask: GalleryCategory.doujinshi.rawValue | GalleryCategory.manga.rawValue
        )
        let home = try GalleryListURLBuilder.url(for: query, page: .number(3), site: .exHentai)
        XCTAssertEqual(home.host, "exhentai.org")
        XCTAssertEqual(queryValue("f_cats", in: home), "6")
        XCTAssertEqual(queryValue("page", in: home), "3")

        let watched = try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .subscriptions),
            page: .initial,
            site: .eHentai
        )
        XCTAssertEqual(watched.path, "/watched")
        XCTAssertNil(queryValue("f_cats", in: watched))
    }

    func testPopularAndTopListURLsMatchAndroidModes() throws {
        let popular = try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .popular, includedCategoryMask: 0),
            page: .initial,
            site: .exHentai
        )
        XCTAssertEqual(popular.absoluteString, "https://exhentai.org/popular")
        XCTAssertThrowsError(try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .popular),
            page: .number(1),
            site: .eHentai
        ))

        let topList = try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .topList(.yesterday)),
            page: .number(2),
            site: .exHentai
        )
        XCTAssertEqual(topList.host, "e-hentai.org")
        XCTAssertEqual(queryValue("tl", in: topList), "15")
        XCTAssertEqual(queryValue("p", in: topList), "2")
    }

    func testUploaderAndTagValuesAreEncodedAsSinglePathComponents() throws {
        let uploader = try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .uploader("artist/name")),
            page: .number(1),
            site: .eHentai
        )
        XCTAssertEqual(
            URLComponents(url: uploader, resolvingAgainstBaseURL: false)?.percentEncodedPath,
            "/uploader/artist%2Fname/1"
        )

        let tag = try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .tag("female:full color")),
            page: .initial,
            site: .eHentai
        )
        XCTAssertEqual(
            URLComponents(url: tag, resolvingAgainstBaseURL: false)?.percentEncodedPath,
            "/tag/female:full%20color"
        )
    }

    func testDateJumpReplacesAnExistingSeekOrJumpWithoutDroppingCursor() throws {
        let query = GalleryListQuery(source: .home)
        let relative = try GalleryListURLBuilder.url(
            for: query,
            page: .dateJump(
                baseCursor: "https://e-hentai.org/?next=123&seek=2025-1-2",
                target: .relative(.sixMonths)
            ),
            site: .eHentai
        )
        XCTAssertEqual(queryValue("next", in: relative), "123")
        XCTAssertEqual(queryValue("jump", in: relative), "6m")
        XCTAssertNil(queryValue("seek", in: relative))

        let exact = try GalleryListURLBuilder.url(
            for: query,
            page: .dateJump(
                baseCursor: "https://e-hentai.org/?prev=456&jump=1d",
                target: .date(GalleryCalendarDate(year: 2024, month: 2, day: 29))
            ),
            site: .eHentai
        )
        XCTAssertEqual(queryValue("prev", in: exact), "456")
        XCTAssertEqual(queryValue("seek", in: exact), "2024-2-29")
        XCTAssertNil(queryValue("jump", in: exact))
    }

    func testCursorRejectsCrossSiteAndMalformedDates() {
        XCTAssertThrowsError(try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .home),
            page: .cursor("https://example.com/?next=1"),
            site: .eHentai
        ))
        XCTAssertThrowsError(try GalleryListURLBuilder.url(
            for: GalleryListQuery(source: .home),
            page: .dateJump(
                baseCursor: "https://e-hentai.org/?next=1",
                target: .date(GalleryCalendarDate(year: 2025, month: 2, day: 31))
            ),
            site: .eHentai
        ))
    }

    func testSearchURLCarriesAdvancedFiltersAndSubscriptionKeyword() throws {
        let advanced = SearchAdvancedOptions(
            searchGalleryTitle: true,
            searchGalleryTags: true,
            searchGalleryDescription: true,
            searchTorrentFilenames: false,
            onlyShowGalleriesWithTorrents: true,
            searchLowWeightTags: true,
            searchDownvotedTags: false,
            searchExpungedGalleries: true,
            disableDefaultFilterLanguage: false,
            disableDefaultFilterUploader: true,
            disableDefaultFilterTags: false
        )
        let options = GallerySearchOptions(
            advanced: advanced,
            minimumRating: 4,
            pageFrom: 20,
            pageTo: 80
        )
        let query = GalleryListQuery(
            source: .search("中文 \"full color\""),
            includedCategoryMask: GalleryCategory.manga.rawValue,
            searchOptions: options
        )

        let url = try GalleryListURLBuilder.url(
            for: query,
            page: .initial,
            site: .eHentai
        )

        XCTAssertEqual(queryValue("f_search", in: url), "中文 \"full color\"")
        XCTAssertEqual(queryValue("f_cats", in: url), "4")
        XCTAssertEqual(queryValue("advsearch", in: url), "1")
        XCTAssertEqual(queryValue("f_sdesc", in: url), "on")
        XCTAssertEqual(queryValue("f_sto", in: url), "on")
        XCTAssertEqual(queryValue("f_sdt1", in: url), "on")
        XCTAssertEqual(queryValue("f_sh", in: url), "on")
        XCTAssertEqual(queryValue("f_sfu", in: url), "on")
        XCTAssertEqual(queryValue("f_srdd", in: url), "4")
        XCTAssertEqual(queryValue("f_spf", in: url), "20")
        XCTAssertEqual(queryValue("f_spt", in: url), "80")

        let subscription = GalleryListQuery(
            source: .subscriptions,
            searchKeyword: "watched",
            searchOptions: GallerySearchOptions(advanced: .default)
        )
        let subscriptionURL = try GalleryListURLBuilder.url(
            for: subscription,
            page: .initial,
            site: .eHentai
        )
        XCTAssertEqual(subscriptionURL.path, "/watched")
        XCTAssertEqual(queryValue("f_search", in: subscriptionURL), "watched")
        XCTAssertEqual(queryValue("f_sname", in: subscriptionURL), "on")
        XCTAssertEqual(queryValue("f_stags", in: subscriptionURL), "on")
    }

    func testImageSearchMultipartMatchesAndroidFieldsAndSiteRoute() throws {
        let image = Data("raw-image-data".utf8)
        let request = GalleryImageSearchRequest(
            imageData: image,
            fileName: "sample.jpg",
            mimeType: "image/jpeg",
            useSimilarityScan: true,
            onlySearchCovers: true,
            showExpunged: true
        )
        let networkRequest = try GalleryImageSearchRequestBuilder.networkRequest(
            for: request,
            site: .exHentai,
            boundary: "TestBoundary"
        )

        XCTAssertEqual(networkRequest.url.host, "upld.exhentai.org")
        XCTAssertEqual(networkRequest.url.path, "/upld/image_lookup.php")
        XCTAssertEqual(networkRequest.method, .post)
        XCTAssertEqual(networkRequest.retryBehavior, .never)
        XCTAssertEqual(
            networkRequest.headers["Content-Type"],
            "multipart/form-data; boundary=TestBoundary"
        )
        let body = String(decoding: try XCTUnwrap(networkRequest.body), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"sfile\"; filename=\"sample.jpg\""))
        XCTAssertTrue(body.contains("raw-image-data"))
        XCTAssertTrue(body.contains("name=\"fs_similar\""))
        XCTAssertTrue(body.contains("name=\"fs_covers\""))
        XCTAssertTrue(body.contains("name=\"fs_exp\""))
        XCTAssertTrue(body.contains("name=\"f_sfile\""))
        XCTAssertTrue(body.hasSuffix("--TestBoundary--\r\n"))
    }

    func testRatingOnlySearchStillUsesAndroidDefaultTitleAndTagScopes() throws {
        let query = SearchQuery(keyword: "rating", minimumRating: 4).listQuery
        let url = try GalleryListURLBuilder.url(for: query, page: .initial, site: .eHentai)
        XCTAssertEqual(queryValue("advsearch", in: url), "1")
        XCTAssertEqual(queryValue("f_sname", in: url), "on")
        XCTAssertEqual(queryValue("f_stags", in: url), "on")
        XCTAssertEqual(queryValue("f_srdd", in: url), "4")
    }

    private func queryValue(_ name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == name }?.value
    }
}
