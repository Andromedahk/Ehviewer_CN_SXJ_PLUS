public protocol DownloadRepository: Sendable {
    func download(gid: Int64) async throws -> DownloadInfo?
    func downloads(state: DownloadState?, label: String?) async throws -> [DownloadInfo]
    func upsertDownload(_ download: DownloadInfo) async throws
    func deleteDownload(gid: Int64, deleteDirectoryBinding: Bool) async throws -> Bool
    func moveDownload(from sourceIndex: Int, to destinationIndex: Int) async throws

    func directoryBinding(gid: Int64) async throws -> DownloadDirectoryBinding?
    func upsertDirectoryBinding(_ binding: DownloadDirectoryBinding) async throws

    func downloadLabels() async throws -> [DownloadLabelRecord]
    func addDownloadLabel(_ label: String, time: Int64) async throws -> DownloadLabelRecord
    func renameDownloadLabel(id: Int64, to newName: String) async throws
    func deleteDownloadLabel(id: Int64, movingDownloadsTo replacement: String?) async throws
}

public extension DownloadRepository {
    /// Ordering is optional for non-SQLite adapters. The UI still works with a stable
    /// in-memory order when an adapter does not implement persistence-level reordering.
    func moveDownload(from sourceIndex: Int, to destinationIndex: Int) async throws {
        throw AppError.unsupported(.backgroundExecution)
    }
}

public protocol LocalGalleryTagRepository: Sendable {
    func replaceLocalTags(gid: Int64, tags: [String], updatedAt: Int64) async throws
    func removeLocalTags(gid: Int64) async throws
    func localTags(gid: Int64) async throws -> [String]
    func hasLocalTags(gid: Int64) async throws -> Bool
    func searchLocalTags(_ query: String) async throws -> Set<Int64>
    func rebuildLocalTagIndex() async throws

    func localTagUpdateSnapshot() async throws -> LocalTagUpdateSnapshot?
    func createLocalTagUpdate(
        mode: LocalTagUpdateMode,
        downloads: [DownloadInfo]
    ) async throws -> LocalTagUpdateSnapshot
    func nextLocalTagUpdateItems(limit: Int) async throws -> [LocalTagUpdateItem]
    func setLocalTagUpdateState(
        _ state: LocalTagUpdateState,
        errorMessage: String?
    ) async throws
    func setLocalTagUpdateCurrentGID(_ gid: Int64?) async throws
    func completeLocalTagUpdateItem(_ item: LocalTagUpdateItem, statusTagged: Bool) async throws
}

public protocol GalleryTagMetadataRepository: Sendable {
    func fetchGalleryTagMetadata(
        _ requests: [GalleryTagMetadataRequest]
    ) async throws -> [GalleryTagMetadataResult]
}

public protocol DownloadTagSynchronizing: Sendable {
    func saveTags(for gallery: Gallery, groups: [GalleryTagGroup]) async
}

public extension DownloadTagSynchronizing {
    func saveTags(for gallery: Gallery) async {
        await saveTags(for: gallery, groups: [])
    }
}

public protocol LocalTagMaintenanceControlling: Sendable {
    func snapshot() async -> LocalTagUpdateSnapshot?
    func updates() async -> AsyncStream<LocalTagUpdateSnapshot?>
    func prepareIndex() async
    func start(mode: LocalTagUpdateMode) async throws
    func resume() async throws
    func pause() async
    func terminate() async
}

public protocol LibraryRepository: Sendable {
    func galleryTags(gid: Int64) async throws -> GalleryTagsRecord?
    func upsertGalleryTags(_ tags: GalleryTagsRecord) async throws

    func history(limit: Int?) async throws -> [HistoryRecord]
    func upsertHistory(_ record: HistoryRecord, maximumCount: Int) async throws
    func deleteHistory(gid: Int64) async throws -> Bool
    func clearHistory() async throws

    func localFavorites() async throws -> [LocalFavoriteRecord]
    func searchLocalFavorites(titleContaining query: String) async throws -> [LocalFavoriteRecord]
    func upsertLocalFavorite(_ favorite: LocalFavoriteRecord) async throws
    func deleteLocalFavorite(gid: Int64) async throws -> Bool

    func bookmarks() async throws -> [BookmarkRecord]
    func upsertBookmark(_ bookmark: BookmarkRecord) async throws
    func deleteBookmark(gid: Int64) async throws -> Bool
}

public protocol SearchRulesRepository: Sendable {
    func savedSearches() async throws -> [SavedSearchRecord]
    func upsertSavedSearch(_ search: SavedSearchRecord) async throws -> SavedSearchRecord
    func deleteSavedSearch(id: Int64) async throws -> Bool
    func moveSavedSearch(from sourceIndex: Int, to destinationIndex: Int) async throws

    func filterRules(enabledOnly: Bool) async throws -> [FilterRuleRecord]
    func upsertFilterRule(_ rule: FilterRuleRecord) async throws -> FilterRuleRecord
    func setFilterRule(id: Int64, isEnabled: Bool) async throws -> Bool
    func deleteFilterRule(id: Int64) async throws -> Bool

    func blacklist() async throws -> [BlacklistRecord]
    func isBlacklisted(username: String) async throws -> Bool
    func upsertBlacklistRecord(_ record: BlacklistRecord) async throws -> BlacklistRecord
    func deleteBlacklistRecord(id: Int64) async throws -> Bool
}

public extension SearchRulesRepository {
    /// Older persistence adapters may not support ordering yet; the SQLite adapter overrides this.
    func moveSavedSearch(from sourceIndex: Int, to destinationIndex: Int) async throws {
        throw AppError.unsupported(.backgroundExecution)
    }
}
