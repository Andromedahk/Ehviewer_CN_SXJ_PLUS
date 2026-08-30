public protocol DownloadRepository: Sendable {
    func download(gid: Int64) async throws -> DownloadInfo?
    func downloads(state: DownloadState?, label: String?) async throws -> [DownloadInfo]
    func upsertDownload(_ download: DownloadInfo) async throws
    func deleteDownload(gid: Int64, deleteDirectoryBinding: Bool) async throws -> Bool

    func directoryBinding(gid: Int64) async throws -> DownloadDirectoryBinding?
    func upsertDirectoryBinding(_ binding: DownloadDirectoryBinding) async throws

    func downloadLabels() async throws -> [DownloadLabelRecord]
    func addDownloadLabel(_ label: String, time: Int64) async throws -> DownloadLabelRecord
    func renameDownloadLabel(id: Int64, to newName: String) async throws
    func deleteDownloadLabel(id: Int64, movingDownloadsTo replacement: String?) async throws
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
