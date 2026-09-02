import Domain
import Foundation
import SQLite3
import XCTest
@testable import Database

final class DatabaseTests: XCTestCase {
    func testFreshDatabaseMigratesToCurrentSchema() async throws {
        let writer = DatabaseWriter()

        try await writer.migrate()

        let version = try await writer.schemaVersion()
        XCTAssertEqual(version, 9)
        XCTAssertEqual(version, DatabaseModule.schemaVersion)
        XCTAssertEqual(DatabaseModule.name, "Database")
    }

    func testMigrationSnapshotIncludesCommittedWALStateInOneSQLiteFile() async throws {
        let sourceURL = try makeTemporaryDatabaseURL()
        let destinationURL = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("migration.db")
        let writer = try DatabaseWriter(url: sourceURL)
        try await writer.upsertDownload(makeDownload(gid: 8_808, title: "Snapshot row"))

        try await writer.exportMigrationSnapshot(to: destinationURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path + "-wal"))

        let restored = try DatabaseWriter(url: destinationURL)
        let restoredDownload = try await restored.download(gid: 8_808)
        let restoredVersion = try await restored.schemaVersion()
        XCTAssertEqual(restoredDownload?.title, "Snapshot row")
        XCTAssertEqual(restoredVersion, DatabaseModule.schemaVersion)
    }

    func testAndroidWiFiDataHandImportsLegacySearchLabelsDownloadAndFavorite() async throws {
        let writer = DatabaseWriter()
        let importer = AndroidWiFiDataImporter(database: writer)
        let gallery: [String: Any] = [
            "gid": 9_009,
            "token": "token",
            "title": "Legacy Wi-Fi",
            "category": 2,
            "rating": 4.5,
            "pages": 3,
            "favoriteSlot": -2,
            "tgList": [["artist:test"]]
        ]
        var download = gallery
        download["state"] = 3
        download["legacy"] = 0
        download["time"] = 123_000
        download["label"] = "Legacy"
        download["finished"] = 3
        download["downloaded"] = 3
        download["remaining"] = 0
        download["speed"] = 0
        download["total"] = 3

        try await importer.importFrame(
            dataType: 1_001,
            payload: try androidDataHand(key: "quick_search", value: [[
                "name": "Saved",
                "mode": 0,
                "category": 0,
                "keyword": "artist:test",
                "advanceSearch": 1,
                "minRating": 3,
                "pageFrom": -1,
                "pageTo": -1,
                "time": 100
            ]])
        )
        try await importer.importFrame(
            dataType: 1_003,
            payload: try androidDataHand(key: "download_label", value: ["Legacy"])
        )
        try await importer.importFrame(
            dataType: 1_002,
            payload: try androidDataHand(key: "download_info", value: [download])
        )
        try await importer.importFrame(
            dataType: 1_004,
            payload: try androidDataHand(key: "favorite_info", value: [gallery])
        )

        let savedSearches = try await writer.savedSearches()
        let labels = try await writer.downloadLabels()
        let restoredDownload = try await writer.download(gid: 9_009)
        let favorite = try await writer.localFavorite(gid: 9_009)
        XCTAssertEqual(savedSearches.first?.minimumRating, 3)
        XCTAssertEqual(labels.map(\.label), ["Legacy"])
        XCTAssertEqual(restoredDownload?.state, .finished)
        XCTAssertEqual(restoredDownload?.simpleTags, ["artist:test"])
        XCTAssertEqual(favorite?.gallery.title, "Legacy Wi-Fi")
    }

    func testDownloadLabelAndDirectoryOperationsAreAtomic() async throws {
        let writer = DatabaseWriter()
        var download = makeDownload(gid: 101, title: "Downloaded")
        download.label = "Old"
        download.time = 2_000

        try await writer.upsertDownload(download)
        let label = try await writer.addDownloadLabel("Old", time: 1_000)
        try await writer.upsertDirectoryBinding(
            DownloadDirectoryBinding(
                gid: 101,
                directoryName: "gallery-101",
                storageType: DownloadDirectoryBinding.smbStorageType,
                storageProfileID: "home-nas"
            )
        )
        try await writer.renameDownloadLabel(id: try XCTUnwrap(label.id), to: "Archive")

        let persisted = try await writer.download(gid: 101)
        let binding = try await writer.directoryBinding(gid: 101)
        XCTAssertEqual(persisted?.label, "Archive")
        XCTAssertEqual(binding?.directoryName, "gallery-101")
        XCTAssertEqual(binding?.storageType, "smb")
        XCTAssertEqual(binding?.storageProfileID, "home-nas")

        try await writer.deleteDownloadLabel(id: try XCTUnwrap(label.id))
        let downloadAfterLabelDeletion = try await writer.download(gid: 101)
        XCTAssertNil(downloadAfterLabelDeletion?.label)

        let deletedDownload = try await writer.deleteDownload(gid: 101)
        let bindingAfterDeletion = try await writer.directoryBinding(gid: 101)
        XCTAssertTrue(deletedDownload)
        XCTAssertNil(bindingAfterDeletion)
    }

    func testMaintenanceRestoreRollsBackListItemWhenBindingIsInvalid() async throws {
        let writer = DatabaseWriter()
        let download = makeDownload(gid: 109, title: "Recoverable")

        do {
            try await writer.restoreDownload(
                download,
                directoryBinding: DownloadDirectoryBinding(gid: -1, directoryName: "109")
            )
            XCTFail("Expected the invalid binding to reject the whole restore transaction")
        } catch {
            // Expected: the directory validation happens after the download upsert, inside one
            // transaction, so observing no row below proves the first write was rolled back.
        }

        let persisted = try await writer.download(gid: download.gid)
        XCTAssertNil(persisted)
    }

    func testDownloadOrderingPersistsAfterMove() async throws {
        let writer = DatabaseWriter()
        for (gid, time) in [(1, 3_000), (2, 2_000), (3, 1_000)] {
            var download = makeDownload(gid: Int64(gid), title: "Download \(gid)")
            download.time = Int64(time)
            try await writer.upsertDownload(download)
        }

        try await writer.moveDownload(from: 0, to: 2)

        let reordered = try await writer.downloads().map(\.gid)
        XCTAssertEqual(reordered, [2, 3, 1])
    }

    func testLocalTagsPersistSearchOfflineAndDeleteWithDownload() async throws {
        let writer = DatabaseWriter()
        var first = makeDownload(gid: 110, title: "First")
        first.simpleTags = ["Artist:Alice", "language:chinese"]
        var second = makeDownload(gid: 111, title: "Second")
        second.simpleTags = ["artist:bob", "language:english"]
        try await writer.upsertDownload(first)
        try await writer.upsertDownload(second)
        try await writer.replaceLocalTags(
            gid: first.gid,
            tags: [" Artist : Alice ", "language:Chinese", "artist:alice"],
            updatedAt: 1_000
        )
        try await writer.replaceLocalTags(
            gid: second.gid,
            tags: second.simpleTags ?? [],
            updatedAt: 2_000
        )

        let persisted = try await writer.download(gid: first.gid)
        let normalized = try await writer.localTags(gid: first.gid)
        let match = try await writer.searchLocalTags("artist:ali  language:chi*")
        let mismatch = try await writer.searchLocalTags("artist:ali  language:eng")

        XCTAssertEqual(persisted?.simpleTags, ["artist:alice", "language:chinese"])
        XCTAssertEqual(normalized, ["artist:alice", "language:chinese"])
        XCTAssertEqual(match, [first.gid])
        XCTAssertTrue(mismatch.isEmpty)

        _ = try await writer.deleteDownload(gid: first.gid)
        let hasTagsAfterDeletion = try await writer.hasLocalTags(gid: first.gid)
        XCTAssertFalse(hasTagsAfterDeletion)
    }

    func testLocalTagUpdateTaskCheckpointsAndSelectsMissingDownloads() async throws {
        let writer = DatabaseWriter()
        let tagged = makeDownload(gid: 120, title: "Tagged")
        let missing = makeDownload(gid: 121, title: "Missing")
        try await writer.upsertDownload(tagged)
        try await writer.upsertDownload(missing)
        try await writer.replaceLocalTags(
            gid: tagged.gid,
            tags: ["artist:known"],
            updatedAt: 1
        )

        let created = try await writer.createLocalTagUpdate(
            mode: .missingOnly,
            downloads: [tagged, missing]
        )
        let items = try await writer.nextLocalTagUpdateItems(limit: 25)
        XCTAssertEqual(created.total, 1)
        XCTAssertEqual(items.map(\.gid), [missing.gid])

        let item = try XCTUnwrap(items.first)
        try await writer.setLocalTagUpdateState(.running, errorMessage: nil)
        try await writer.setLocalTagUpdateCurrentGID(item.gid)
        try await writer.completeLocalTagUpdateItem(item, statusTagged: true)
        try await writer.setLocalTagUpdateState(.completed, errorMessage: nil)

        let persistedSnapshot = try await writer.localTagUpdateSnapshot()
        let completed = try XCTUnwrap(persistedSnapshot)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.completed, 1)
        XCTAssertEqual(completed.statusTagged, 1)
        XCTAssertNil(completed.currentGID)
        let remainingItems = try await writer.nextLocalTagUpdateItems(limit: 25)
        XCTAssertTrue(remainingItems.isEmpty)
    }

    func testLibrarySearchBookmarkTagsFiltersAndBlacklistRoundTrip() async throws {
        let writer = DatabaseWriter()
        let gallery = makeGallery(gid: 202, title: "100% Swift_book")

        try await writer.upsertHistory(HistoryRecord(gallery: gallery, mode: 2, time: 5_000))
        try await writer.upsertLocalFavorite(LocalFavoriteRecord(gallery: gallery, time: 6_000))
        try await writer.upsertBookmark(BookmarkRecord(gallery: gallery, page: 7, time: 7_000))

        var tags = GalleryTagsRecord(gid: gallery.gid)
        tags.artist = "artist:value"
        tags.language = "language:english"
        tags.createdAt = 1_000
        tags.updatedAt = 2_000
        try await writer.upsertGalleryTags(tags)

        let saved = try await writer.upsertSavedSearch(
            SavedSearchRecord(
                name: "Favorites",
                mode: 1,
                category: 3,
                keyword: "swift",
                advancedSearch: 4,
                minimumRating: 2,
                pageFrom: 10,
                pageTo: 100,
                time: 8_000
            )
        )
        let filter = try await writer.upsertFilterRule(
            FilterRuleRecord(mode: 3, text: "blocked-tag", isEnabled: true)
        )
        let blocked = try await writer.upsertBlacklistRecord(
            BlacklistRecord(username: "commenter", reason: "spam", addedAt: "2026-08-29")
        )

        let history = try await writer.history()
        let matchingFavorites = try await writer.searchLocalFavorites(titleContaining: "% Swift_")
        let bookmark = try await writer.bookmark(gid: gallery.gid)
        let persistedTags = try await writer.galleryTags(gid: gallery.gid)
        let persistedSearch = try await writer.savedSearch(id: try XCTUnwrap(saved.id))
        let enabledRules = try await writer.filterRules(enabledOnly: true)
        let isBlocked = try await writer.isBlacklisted(username: "commenter")
        let blacklist = try await writer.blacklist()

        XCTAssertEqual(history.first?.mode, 2)
        XCTAssertEqual(
            matchingFavorites.map(\.gid),
            [gallery.gid]
        )
        XCTAssertEqual(bookmark?.page, 7)
        XCTAssertEqual(persistedTags?.artist, "artist:value")
        XCTAssertEqual(persistedSearch?.pageTo, 100)
        XCTAssertEqual(enabledRules, [filter])
        XCTAssertTrue(isBlocked)
        XCTAssertEqual(blacklist, [blocked])
    }

    func testLocalLibraryAndRulesSupportOrdinaryCrud() async throws {
        let writer = DatabaseWriter()
        let gallery = makeGallery(gid: 212, title: "CRUD gallery")

        try await writer.upsertHistory(HistoryRecord(gallery: gallery, mode: 1, time: 10))
        try await writer.upsertLocalFavorite(LocalFavoriteRecord(gallery: gallery, time: 20))
        try await writer.upsertBookmark(BookmarkRecord(gallery: gallery, page: 4, time: 30))

        let history = try await writer.history()
        let favorites = try await writer.localFavorites()
        let bookmarks = try await writer.bookmarks()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(favorites.count, 1)
        XCTAssertEqual(bookmarks.first?.page, 4)

        var filter = try await writer.upsertFilterRule(
            FilterRuleRecord(mode: 2, text: "spoiler", isEnabled: true)
        )
        filter.text = "updated"
        filter.isEnabled = false
        filter = try await writer.upsertFilterRule(filter)
        let persistedFilters = try await writer.filterRules()
        let enabledFilters = try await writer.filterRules(enabledOnly: true)
        let filterID = try XCTUnwrap(filter.id)
        let didEnableFilter = try await writer.setFilterRule(id: filterID, isEnabled: true)
        let enabledFiltersAfterToggle = try await writer.filterRules(enabledOnly: true)
        XCTAssertEqual(persistedFilters, [filter])
        XCTAssertTrue(enabledFilters.isEmpty)
        XCTAssertTrue(didEnableFilter)
        XCTAssertEqual(enabledFiltersAfterToggle.count, 1)

        var blocked = try await writer.upsertBlacklistRecord(
            BlacklistRecord(username: "old-name", reason: "old")
        )
        blocked.username = "new-name"
        blocked.reason = "updated"
        blocked = try await writer.upsertBlacklistRecord(blocked)
        let persistedBlacklist = try await writer.blacklist()
        let isBlocked = try await writer.isBlacklisted(username: "new-name")
        let blacklistID = try XCTUnwrap(blocked.id)
        XCTAssertEqual(persistedBlacklist, [blocked])
        XCTAssertTrue(isBlocked)

        let deletedHistory = try await writer.deleteHistory(gid: gallery.gid)
        let deletedFavorite = try await writer.deleteLocalFavorite(gid: gallery.gid)
        let deletedBookmark = try await writer.deleteBookmark(gid: gallery.gid)
        let deletedFilter = try await writer.deleteFilterRule(id: filterID)
        let deletedBlacklist = try await writer.deleteBlacklistRecord(id: blacklistID)
        let historyAfterDeletion = try await writer.history()
        let favoritesAfterDeletion = try await writer.localFavorites()
        let bookmarksAfterDeletion = try await writer.bookmarks()
        let blacklistAfterDeletion = try await writer.blacklist()
        XCTAssertTrue(deletedHistory)
        XCTAssertTrue(deletedFavorite)
        XCTAssertTrue(deletedBookmark)
        XCTAssertTrue(deletedFilter)
        XCTAssertTrue(deletedBlacklist)
        XCTAssertTrue(historyAfterDeletion.isEmpty)
        XCTAssertTrue(favoritesAfterDeletion.isEmpty)
        XCTAssertTrue(bookmarksAfterDeletion.isEmpty)
        XCTAssertTrue(blacklistAfterDeletion.isEmpty)
    }

    func testTransactionRollsBackAllChanges() async throws {
        enum ExpectedFailure: Error { case stop }
        let writer = DatabaseWriter()
        let download = makeDownload(gid: 303, title: "Rollback")
        try await writer.upsertDownload(download)

        do {
            let _: Bool = try await writer.withTransaction { database in
                // deleteDownload has its own transaction, so this also exercises nested savepoints.
                _ = try database.deleteDownload(gid: download.gid)
                try database.upsertBookmark(
                    BookmarkRecord(gallery: download.gallery, page: 2, time: 1)
                )
                throw ExpectedFailure.stop
            }
            XCTFail("The transaction should throw")
        } catch ExpectedFailure.stop {
            // Expected.
        }

        let persistedDownload = try await writer.download(gid: 303)
        let persistedBookmark = try await writer.bookmark(gid: 303)
        XCTAssertEqual(persistedDownload?.title, "Rollback")
        XCTAssertNil(persistedBookmark)
    }

    func testDomainRepositoryMapsSQLiteFailuresToAppError() async throws {
        let store: any DownloadRepository = SQLiteDataStore(writer: DatabaseWriter())
        _ = try await store.addDownloadLabel("Duplicate", time: 1)

        do {
            _ = try await store.addDownloadLabel("Duplicate", time: 2)
            XCTFail("A duplicate label should be rejected")
        } catch let error as AppError {
            XCTAssertEqual(error, .database(.constraintViolation))
        }
    }

    func testActorSerializesConcurrentWrites() async throws {
        let writer = DatabaseWriter()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for gid in 1...100 {
                group.addTask {
                    let gallery = Self.makeGallery(gid: Int64(gid), title: "Gallery \(gid)")
                    try await writer.upsertLocalFavorite(
                        LocalFavoriteRecord(gallery: gallery, time: Int64(gid))
                    )
                }
            }
            try await group.waitForAll()
        }

        let favorites = try await writer.localFavorites()
        XCTAssertEqual(favorites.count, 100)
        XCTAssertEqual(Set(favorites.map(\.gid)).count, 100)
    }

    func testReliabilityDatabaseUpgradeFromAndroidV6PreservesRowsAndBindings() async throws {
        let url = try makeTemporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try createVersionSixDatabase(at: url)

        let writer = try DatabaseWriter(url: url)

        let version = try await writer.schemaVersion()
        XCTAssertEqual(version, 9)
        let download = try await writer.download(gid: 404)
        XCTAssertEqual(download?.title, "Legacy row")
        XCTAssertNil(download?.archiveUri)
        let binding = try await writer.directoryBinding(gid: 404)
        XCTAssertEqual(binding?.directoryName, "legacy-404")
        XCTAssertEqual(binding?.storageType, DownloadDirectoryBinding.localStorageType)
        XCTAssertNil(binding?.storageProfileID)
    }

    private static func makeGallery(gid: Int64, title: String) -> Gallery {
        var gallery = Gallery(gid: gid)
        gallery.token = "token-\(gid)"
        gallery.title = title
        gallery.titleJpn = "JP \(title)"
        gallery.thumb = "https://example.invalid/\(gid).jpg"
        gallery.category = 2
        gallery.posted = "2026-08-29"
        gallery.uploader = "tester"
        gallery.rating = 4.5
        gallery.simpleLanguage = "EN"
        return gallery
    }

    private func makeGallery(gid: Int64, title: String) -> Gallery {
        Self.makeGallery(gid: gid, title: title)
    }

    private func makeDownload(gid: Int64, title: String) -> DownloadInfo {
        var download = DownloadInfo(gallery: makeGallery(gid: gid, title: title))
        download.state = .finished
        download.time = 1_000
        return download
    }

    private func makeTemporaryDatabaseURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EhViewerDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("eh.db")
    }

    private func androidDataHand(key: String, value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "messageType": 2,
            "dataType": 0,
            "data": [key: value],
            "totalSize": 1,
            "part": 1
        ])
    }

    private func createVersionSixDatabase(at url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            throw DatabaseError.openFailed(code: SQLITE_CANTOPEN, message: "test database")
        }
        defer { sqlite3_close_v2(handle) }

        let statements = [
            "PRAGMA user_version = 6",
            """
            CREATE TABLE DOWNLOADS (
                GID INTEGER PRIMARY KEY NOT NULL, TOKEN TEXT, TITLE TEXT, TITLE_JPN TEXT,
                THUMB TEXT, CATEGORY INTEGER NOT NULL, POSTED TEXT, UPLOADER TEXT,
                RATING REAL NOT NULL, SIMPLE_LANGUAGE TEXT, STATE INTEGER NOT NULL,
                LEGACY INTEGER NOT NULL, TIME INTEGER NOT NULL, LABEL TEXT
            )
            """,
            """
            CREATE TABLE DOWNLOAD_DIRNAME (
                GID INTEGER PRIMARY KEY NOT NULL, DIRNAME TEXT
            )
            """,
            """
            INSERT INTO DOWNLOADS (
                GID, TITLE, CATEGORY, RATING, STATE, LEGACY, TIME
            ) VALUES (404, 'Legacy row', 2, 4.0, 3, 0, 1000)
            """,
            "INSERT INTO DOWNLOAD_DIRNAME (GID, DIRNAME) VALUES (404, 'legacy-404')"
        ]

        for statement in statements {
            let result = sqlite3_exec(handle, statement, nil, nil, nil)
            guard result == SQLITE_OK else {
                throw DatabaseError.statementFailed(
                    code: result,
                    message: String(cString: sqlite3_errmsg(handle)),
                    sql: statement
                )
            }
        }
    }
}
