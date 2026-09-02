import Foundation
import Domain
import XCTest
@testable import Features

final class FeaturesTests: XCTestCase {
    func testWebLoginNavigationAllowsCloudflareChallengeWithoutOpeningExternalSites() {
        XCTAssertTrue(LoginNavigationPolicy.allows(
            URL(string: "https://forums.e-hentai.org/index.php?act=Login"),
            isMainFrame: true
        ))
        XCTAssertTrue(LoginNavigationPolicy.allows(
            URL(string: "https://challenges.cloudflare.com/cdn-cgi/challenge-platform/flow"),
            isMainFrame: false
        ))
        XCTAssertTrue(LoginNavigationPolicy.allows(
            URL(string: "about:blank"),
            isMainFrame: false
        ))
        XCTAssertTrue(LoginNavigationPolicy.allows(
            URL(string: "about:srcdoc"),
            isMainFrame: false
        ))
        XCTAssertFalse(LoginNavigationPolicy.allows(
            URL(string: "about:blank"),
            isMainFrame: true
        ))
        XCTAssertFalse(LoginNavigationPolicy.allows(
            URL(string: "https://example.com/phishing"),
            isMainFrame: true
        ))
        XCTAssertFalse(LoginNavigationPolicy.allows(
            URL(string: "http://e-hentai.org/"),
            isMainFrame: true
        ))
    }

    func testFeatureAreasAreRegistered() {
        XCTAssertTrue(FeaturesModule.plannedAreas.contains("Reader"))
        XCTAssertEqual(FeaturesModule.name, "Features")
        XCTAssertTrue(FeaturesModule.implementedShellAreas.contains("MainNavigation"))
        XCTAssertTrue(FeaturesModule.implementedShellAreas.contains("SettingsForms"))
        XCTAssertTrue(FeaturesModule.implementedShellAreas.contains("UIKitReader"))
        XCTAssertTrue(FeaturesModule.implementedShellAreas.contains("ReaderSystemControls"))
        XCTAssertTrue(FeaturesModule.implementedShellAreas.contains("Diagnostics"))
        XCTAssertTrue(FeaturesModule.implementedShellAreas.contains("VersionChecking"))
    }

    func testReaderViewportPolicyCoversScalingContinuousDirectionsAndJumpBounds() {
        let image = CGSize(width: 1_000, height: 2_000)
        let viewport = CGSize(width: 400, height: 800)

        XCTAssertEqual(
            ReaderViewportPolicy.displaySize(imageSize: image, viewport: viewport, scaling: .fitWidth),
            CGSize(width: 400, height: 800)
        )
        XCTAssertEqual(
            ReaderViewportPolicy.displaySize(imageSize: image, viewport: viewport, scaling: .original),
            image
        )
        XCTAssertEqual(
            ReaderViewportPolicy.continuousItemSize(
                imageSize: image,
                viewport: viewport,
                direction: .vertical
            ),
            CGSize(width: 400, height: 800)
        )
        XCTAssertEqual(
            ReaderViewportPolicy.continuousItemSize(
                imageSize: CGSize(width: 2_000, height: 1_000),
                viewport: viewport,
                direction: .leftToRight
            ),
            CGSize(width: 1_600, height: 800)
        )
        XCTAssertEqual(
            ReaderLayoutPolicy.displayMode(requested: .paged, direction: .vertical),
            .continuous
        )
        XCTAssertEqual(
            ReaderLayoutPolicy.displayMode(requested: .paged, direction: .rightToLeft),
            .paged
        )
        XCTAssertEqual(
            ReaderLayoutPolicy.pageSpacing(displayMode: .continuous),
            8
        )
        XCTAssertEqual(
            ReaderLayoutPolicy.pageSpacing(displayMode: .paged),
            0
        )
        XCTAssertEqual(ReaderViewportPolicy.clampedPage(-10, pageCount: 12), 0)
        XCTAssertEqual(ReaderViewportPolicy.clampedPage(99, pageCount: 12), 11)
        XCTAssertEqual(ReaderUIStartPosition(configurationValue: "bottomLeft"), .bottomLeft)
        XCTAssertEqual(ReaderUIStartPosition(configurationValue: "invalid"), .topRight)
        XCTAssertEqual(ReaderUIStartPosition.bottomRight.horizontalAlignment, 1)
        XCTAssertEqual(ReaderUIStartPosition.bottomRight.verticalAlignment, 1)
        XCTAssertEqual(ReaderHUDFormatter.batteryPercentage(level: 0.756), 76)
        XCTAssertNil(ReaderHUDFormatter.batteryPercentage(level: -1))
        XCTAssertEqual(ReaderHUDFormatter.pageText(page: 99, pageCount: 12), "12 / 12")
    }

    func testThemeOptionsIncludeSystemDarkAndPureBlackModes() {
        XCTAssertEqual(AppTheme.allCases.count, 4)
        XCTAssertNil(AppTheme.automatic.colorScheme)
        XCTAssertEqual(AppTheme.light.colorScheme, .light)
        XCTAssertEqual(AppTheme.dark.colorScheme, .dark)
        XCTAssertTrue(AppTheme.black.usesPureBlackBackground)
    }

    func testMigratedResourcesCoverLanguagesIconsCategoriesAndTagTranslations() {
        XCTAssertEqual(
            AppLocalization.string(.navHome, locale: Locale(identifier: "en")),
            "Home"
        )
        XCTAssertEqual(
            AppLocalization.string(.navHome, locale: Locale(identifier: "zh-TW")),
            "首頁"
        )
        XCTAssertEqual(
            AppLocalization.string(.categoryDoujinshi, locale: Locale(identifier: "ja")),
            "同人誌"
        )
        XCTAssertEqual(AppIcon.downloads.systemName, "arrow.down.circle")
        XCTAssertEqual(AppIcon.downloads.androidResourceName, "v_download_x24")
        XCTAssertEqual(
            GalleryCategoryPresentation.androidColorHex(for: GalleryCategory.doujinshi.rawValue),
            "#F44336"
        )
        XCTAssertEqual(
            GalleryCategoryPresentation.title(
                for: GalleryCategory.manga.rawValue,
                locale: Locale(identifier: "en")
            ),
            "MANGA"
        )
        XCTAssertEqual(TagTranslationCatalog.bundled.localeIdentifier, "zh-Hans")
        XCTAssertEqual(
            TagTranslationCatalog.bundled.translation(namespace: "female", tag: "big breasts"),
            "巨乳"
        )
        XCTAssertEqual(
            TagTranslationCatalog.bundled.namespaceTitle("language"),
            "语言"
        )
    }

    func testErrorPresenterMapsDomainErrorWithoutExposingImplementationDetails() {
        let presentation = ErrorPresenter.presentation(for: .network(.timeout))

        XCTAssertEqual(presentation.title, "请求超时")
        XCTAssertTrue(presentation.message.contains("稍后"))
        XCTAssertFalse(presentation.message.contains("URLError"))
    }

    func testDiagnosticsRedactCredentialsAndVersionComparisonUsesNumericComponents() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EhViewerDiagnostics-(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try FileDiagnosticStore(rootURL: root)
        store.recordLog(DiagnosticLogEntry(
            level: .warning,
            message: "request failed: token=secret-token",
            metadata: ["Authorization": "Bearer secret-token", "status": "500"]
        ))
        store.recordParseFailure(
            operation: "gallery-detail",
            requestURL: URL(string: "https://example.com/g/1?token=secret-token")!,
            statusCode: 500,
            responseHeaders: ["Cookie": "sid=secret-cookie"],
            responseBody: Data(#"{"token":"secret-token"}"#.utf8),
            errorDescription: "invalidJSON"
        )

        var snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.logs.count, 1)
        XCTAssertFalse(snapshot.logs[0].message.contains("secret-token"))
        XCTAssertEqual(snapshot.logs[0].metadata["Authorization"], "<redacted>")
        XCTAssertNil(snapshot.parseFailures[0].responseBody)
        XCTAssertEqual(snapshot.parseFailures[0].requestURL, "https://example.com/g/1")

        await store.setSaveParseErrorBodies(true)
        store.recordParseFailure(
            operation: "reader-page",
            requestURL: URL(string: "https://example.com/s/1")!,
            statusCode: 200,
            responseHeaders: [:],
            responseBody: Data(#"{"token":"another-secret"}"#.utf8),
            errorDescription: "invalidJSON"
        )
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.parseFailures.count, 2)
        XCTAssertTrue(snapshot.parseFailures[1].responseBody?.contains("<redacted>") == true)
        XCTAssertFalse(snapshot.parseFailures[1].responseBody?.contains("another-secret") == true)

        let appInfo = AppVersionInfo(
            name: "EhViewer",
            version: "1.0.0",
            build: "1",
            bundleIdentifier: "org.ehviewer.ios",
            distribution: .sourceBuild,
            projectURL: URL(string: "https://example.com/project")!,
            releasesURL: URL(string: "https://example.com/releases")!,
            issuesURL: URL(string: "https://example.com/issues")!,
            authorEmail: ""
        )
        let exportURL = try await store.export(application: appInfo)
        defer { try? FileManager.default.removeItem(at: exportURL) }
        let exported = String(decoding: try Data(contentsOf: exportURL), as: UTF8.self)
        XCTAssertFalse(exported.contains("secret-token"))
        XCTAssertFalse(exported.contains("another-secret"))

        try await store.clear()
        snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.logs.isEmpty)
        XCTAssertTrue(snapshot.parseFailures.isEmpty)

        XCTAssertTrue(VersionNumber.isNewer("v1.10.0", than: "1.9.9"))
        XCTAssertFalse(VersionNumber.isNewer("1.2.0", than: "1.2"))
    }

    func testGalleryListStateKeepsTypedFailureAndGalleryPayload() {
        var gallery = Gallery(gid: 42)
        gallery.title = "测试图库"

        XCTAssertEqual(GalleryListState.content([gallery]), .content([gallery]))
        XCTAssertEqual(
            GalleryListState.failed(.quotaExceeded),
            .failed(.quotaExceeded)
        )
    }

    func testSearchQueryValidatesPageRangeAndBuildsAndroidCompatibleModes() {
        let invalid = SearchQuery(
            keyword: "  ",
            pageFrom: 30,
            pageTo: 10
        )
        XCTAssertEqual(invalid.validationMessage, "请输入关键词、上传者或标签。")

        let query = SearchQuery(
            keyword: "artist",
            scope: .subscriptions,
            categories: [.manga, .doujinshi],
            advanced: .default,
            minimumRating: 3,
            pageFrom: 2,
            pageTo: 8,
            selectedTags: ["language:chinese", "language:chinese"]
        )
        XCTAssertEqual(query.effectiveKeyword, "artist l:\"chinese$\"")
        XCTAssertEqual(query.listQuery.source, .subscriptions)
        XCTAssertEqual(query.listQuery.searchKeyword, "artist l:\"chinese$\"")
        XCTAssertEqual(query.listQuery.includedCategoryMask, 6)
        XCTAssertEqual(query.listQuery.searchOptions?.minimumRating, 3)

        let restored = SearchQuery(savedSearch: query.savedSearchRecord(name: "艺术"))
        XCTAssertEqual(restored.scope, .subscriptions)
        XCTAssertEqual(restored.effectiveKeyword, query.effectiveKeyword)
        XCTAssertEqual(restored.categories, query.categories)
        XCTAssertEqual(restored.minimumRating, 3)
        XCTAssertEqual(restored.pageFrom, 2)
        XCTAssertEqual(restored.pageTo, 8)
    }

    func testSearchHistoryStoreKeepsRecentValuesUnique() async {
        let settings = TestSettingsStore()
        let store = await MainActor.run {
            SearchHistoryStore(settings: settings, limit: 3)
        }

        await MainActor.run {
            store.record("中文")
            store.record("english")
            store.record("中文")
        }
        let entries = await MainActor.run { store.entries }
        XCTAssertEqual(entries, ["中文", "english"])
    }

    func testSearchSuggestionsCombineHistoryAndExactTagSyntax() {
        let suggestions = SearchSuggestionEngine.suggestions(
            for: "landscape big",
            history: ["landscape book", "other"],
            tagGroups: SearchTagCatalog.defaultGroups
        )
        let tag = suggestions.first { $0.value == "female:big breasts" }
        XCTAssertEqual(tag?.detail, "巨乳")
        XCTAssertEqual(tag?.replacement, "landscape  f:\"big breasts$\"")

        let history = SearchSuggestionEngine.suggestions(
            for: "land",
            history: ["landscape book", "other"],
            tagGroups: []
        )
        XCTAssertEqual(history.first?.kind, .history)
        XCTAssertEqual(history.first?.replacement, "landscape book")
    }

    func testLocalLibraryRecordsExposeSearchableMetadataAndBookmarkPage() {
        var gallery = Gallery(gid: 99)
        gallery.title = "夜景画集"
        gallery.titleJpn = "夜景"
        gallery.uploader = "artist"
        gallery.simpleTags = ["landscape"]

        let record = LocalGalleryRecord.bookmark(
            BookmarkRecord(gallery: gallery, page: 6, time: 1_000)
        )

        XCTAssertEqual(record.section, .bookmarks)
        XCTAssertEqual(record.bookmarkPage, 6)
        XCTAssertTrue(record.searchableText.contains("夜景画集"))
        XCTAssertTrue(record.searchableText.contains("artist"))
        XCTAssertTrue(record.searchableText.contains("landscape"))
    }

    func testExternalEntryRouterResolvesWebLinksAndSearchURLs() {
        let detail = ExternalEntryRouter.route(
            for: URL(string: "https://e-hentai.org/g/123/abcdef1234/")!
        )
        XCTAssertEqual(detail, .gallery(gid: 123, token: "abcdef1234", page: nil))

        let page = ExternalEntryRouter.route(
            for: URL(string: "https://exhentai.org/s/abcdef1234/123-7")!
        )
        XCTAssertEqual(page, .gallery(gid: 123, token: "abcdef1234", page: 6))

        let search = ExternalEntryRouter.route(
            for: URL(string: "https://e-hentai.org/?f_search=landscape+book")!
        )
        XCTAssertEqual(search, .search(SearchQuery(keyword: "landscape book")))
    }

    func testExternalEntryRouterNormalizesSharedTextAndClipboardURLs() {
        let route = ExternalEntryRouter.route(forSharedText: "  landscape\n  book  ")
        XCTAssertEqual(route, .search(SearchQuery(keyword: "landscape book")))

        let linkedText = ExternalEntryRouter.route(
            forSharedText: "打开这个链接：\nhttps://e-hentai.org/g/42/0123456789/。"
        )
        XCTAssertEqual(linkedText, .gallery(gid: 42, token: "0123456789", page: nil))
        XCTAssertEqual(
            ClipboardLinkAction.extractGalleryURL(
                from: "https://e-hentai.org/g/42/0123456789/"
            )?.host,
            "e-hentai.org"
        )
    }

    func testExternalEntryRouterHandlesCustomShareURLsAndFiles() {
        let text = ExternalEntryRouter.route(
            for: URL(string: "ehviewer://share/text?text=快速%20搜索")!
        )
        XCTAssertEqual(text, .search(SearchQuery(keyword: "快速 搜索")))

        let image = ExternalEntryRouter.route(
            for: URL(string: "ehviewer://share/image?path=%2Ftmp%2Fshared.jpg")!
        )
        XCTAssertEqual(image, .imageFile(URL(fileURLWithPath: "/tmp/shared.jpg")))

        let archive = ExternalEntryRouter.route(
            for: URL(fileURLWithPath: "/tmp/imported.cbz")
        )
        XCTAssertEqual(archive, .archiveFile(URL(fileURLWithPath: "/tmp/imported.cbz")))
    }

    func testFilterModeOptionsMatchAndroidFilterModes() {
        XCTAssertEqual(FilterModeOption.title.rawValue, 0)
        XCTAssertEqual(FilterModeOption.uploader.rawValue, 1)
        XCTAssertEqual(FilterModeOption.tag.rawValue, 2)
        XCTAssertEqual(FilterModeOption.tagNamespace.rawValue, 3)
        XCTAssertEqual(FilterModeOption.option(for: 2)?.title, "标签")
    }

    @MainActor
    func testSearchSessionPersistsQueryResultsAndCursor() async {
        let settings = TestSettingsStore()
        let query = SearchQuery(keyword: "restored")
        let snapshot = GalleryListSnapshot(
            query: query.listQuery,
            galleries: [Gallery(gid: 42)],
            pageResult: GalleryListResult(
                pages: -1,
                nextHref: "https://e-hentai.org/?next=42",
                galleries: [Gallery(gid: 42)]
            ),
            currentPage: 1
        )
        let store = SearchSessionStore(settings: settings)
        store.begin(.text(query))
        store.update(snapshot: snapshot, for: .text(query))
        await store.persistNow()

        let restored = SearchSessionStore(settings: settings)
        await restored.restore()
        XCTAssertEqual(restored.state?.origin, .text(query))
        XCTAssertEqual(restored.state?.snapshot, snapshot)
    }
}

private actor TestSettingsStore: SettingsStore {
    private var values: [String: String] = [:]

    func bool(forKey key: String, defaultValue: Bool) async -> Bool { defaultValue }
    func integer(forKey key: String, defaultValue: Int) async -> Int { defaultValue }
    func double(forKey key: String, defaultValue: Double) async -> Double { defaultValue }
    func string(forKey key: String, defaultValue: String?) async -> String? {
        values[key] ?? defaultValue
    }
    func set(_ value: Bool, forKey key: String) async {}
    func set(_ value: Int, forKey key: String) async {}
    func set(_ value: Double, forKey key: String) async {}
    func set(_ value: String?, forKey key: String) async {
        if let value { values[key] = value } else { values.removeValue(forKey: key) }
    }
    func removeValue(forKey key: String) async { values.removeValue(forKey: key) }
    func containsValue(forKey key: String) async -> Bool { values[key] != nil }
}
