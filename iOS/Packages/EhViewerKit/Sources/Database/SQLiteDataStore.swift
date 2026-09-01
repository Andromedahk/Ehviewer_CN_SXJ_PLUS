import Domain

/// Repository adapter injected into features and use cases.
///
/// It keeps the SQLite actor itself out of `Domain` while satisfying the domain persistence ports.
public struct SQLiteDataStore: DownloadRepository, DownloadMaintenanceRepository, LibraryRepository,
    SearchRulesRepository, LocalGalleryTagRepository, Sendable {
    public let writer: DatabaseWriter

    public init(writer: DatabaseWriter) {
        self.writer = writer
    }

    public func download(gid: Int64) async throws -> DownloadInfo? {
        try await mapped { try await $0.download(gid: gid) }
    }

    public func downloads(state: DownloadState?, label: String?) async throws -> [DownloadInfo] {
        try await mapped { try await $0.downloads(state: state, label: label) }
    }

    public func upsertDownload(_ download: DownloadInfo) async throws {
        try await mapped { try await $0.upsertDownload(download) }
    }

    public func deleteDownload(gid: Int64, deleteDirectoryBinding: Bool) async throws -> Bool {
        try await mapped {
            try await $0.deleteDownload(
                gid: gid,
                deleteDirectoryBinding: deleteDirectoryBinding
            )
        }
    }

    public func moveDownload(from sourceIndex: Int, to destinationIndex: Int) async throws {
        try await mapped { try await $0.moveDownload(from: sourceIndex, to: destinationIndex) }
    }

    public func directoryBinding(gid: Int64) async throws -> DownloadDirectoryBinding? {
        try await mapped { try await $0.directoryBinding(gid: gid) }
    }

    public func upsertDirectoryBinding(_ binding: DownloadDirectoryBinding) async throws {
        try await mapped { try await $0.upsertDirectoryBinding(binding) }
    }

    public func maintenanceDownloads() async throws -> [DownloadInfo] {
        try await downloads(state: nil, label: nil)
    }

    public func maintenanceDirectoryBindings() async throws -> [DownloadDirectoryBinding] {
        try await mapped { try await $0.allDirectoryBindings() }
    }

    public func restoreDownload(
        _ download: DownloadInfo,
        directoryBinding: DownloadDirectoryBinding
    ) async throws {
        try await mapped {
            try await $0.restoreDownload(download, directoryBinding: directoryBinding)
        }
    }

    public func updateDownloadState(gid: Int64, state: DownloadState) async throws -> Bool {
        try await mapped { try await $0.updateDownloadState(gid: gid, state: state) }
    }

    public func deleteMaintenanceDirectoryBinding(gid: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteDirectoryBinding(gid: gid) }
    }

    public func downloadLabels() async throws -> [DownloadLabelRecord] {
        try await mapped { try await $0.downloadLabels() }
    }

    public func addDownloadLabel(_ label: String, time: Int64) async throws -> DownloadLabelRecord {
        try await mapped { try await $0.addDownloadLabel(label, time: time) }
    }

    public func renameDownloadLabel(id: Int64, to newName: String) async throws {
        try await mapped { try await $0.renameDownloadLabel(id: id, to: newName) }
    }

    public func deleteDownloadLabel(id: Int64, movingDownloadsTo replacement: String?) async throws {
        try await mapped {
            try await $0.deleteDownloadLabel(id: id, movingDownloadsTo: replacement)
        }
    }

    public func replaceLocalTags(gid: Int64, tags: [String], updatedAt: Int64) async throws {
        try await mapped { try await $0.replaceLocalTags(gid: gid, tags: tags, updatedAt: updatedAt) }
    }

    public func removeLocalTags(gid: Int64) async throws {
        try await mapped { try await $0.removeLocalTags(gid: gid) }
    }

    public func localTags(gid: Int64) async throws -> [String] {
        try await mapped { try await $0.localTags(gid: gid) }
    }

    public func hasLocalTags(gid: Int64) async throws -> Bool {
        try await mapped { try await $0.hasLocalTags(gid: gid) }
    }

    public func searchLocalTags(_ query: String) async throws -> Set<Int64> {
        try await mapped { try await $0.searchLocalTags(query) }
    }

    public func rebuildLocalTagIndex() async throws {
        try await mapped { try await $0.rebuildLocalTagIndex() }
    }

    public func localTagUpdateSnapshot() async throws -> LocalTagUpdateSnapshot? {
        try await mapped { try await $0.localTagUpdateSnapshot() }
    }

    public func createLocalTagUpdate(
        mode: LocalTagUpdateMode,
        downloads: [DownloadInfo]
    ) async throws -> LocalTagUpdateSnapshot {
        try await mapped { try await $0.createLocalTagUpdate(mode: mode, downloads: downloads) }
    }

    public func nextLocalTagUpdateItems(limit: Int) async throws -> [LocalTagUpdateItem] {
        try await mapped { try await $0.nextLocalTagUpdateItems(limit: limit) }
    }

    public func setLocalTagUpdateState(
        _ state: LocalTagUpdateState,
        errorMessage: String?
    ) async throws {
        try await mapped { try await $0.setLocalTagUpdateState(state, errorMessage: errorMessage) }
    }

    public func setLocalTagUpdateCurrentGID(_ gid: Int64?) async throws {
        try await mapped { try await $0.setLocalTagUpdateCurrentGID(gid) }
    }

    public func completeLocalTagUpdateItem(
        _ item: LocalTagUpdateItem,
        statusTagged: Bool
    ) async throws {
        try await mapped {
            try await $0.completeLocalTagUpdateItem(item, statusTagged: statusTagged)
        }
    }

    public func galleryTags(gid: Int64) async throws -> GalleryTagsRecord? {
        try await mapped { try await $0.galleryTags(gid: gid) }
    }

    public func upsertGalleryTags(_ tags: GalleryTagsRecord) async throws {
        try await mapped { try await $0.upsertGalleryTags(tags) }
    }

    public func history(limit: Int?) async throws -> [HistoryRecord] {
        try await mapped { try await $0.history(limit: limit) }
    }

    public func upsertHistory(_ record: HistoryRecord, maximumCount: Int) async throws {
        try await mapped { try await $0.upsertHistory(record, maximumCount: maximumCount) }
    }

    public func deleteHistory(gid: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteHistory(gid: gid) }
    }

    public func clearHistory() async throws {
        try await mapped { try await $0.clearHistory() }
    }

    public func localFavorites() async throws -> [LocalFavoriteRecord] {
        try await mapped { try await $0.localFavorites() }
    }

    public func searchLocalFavorites(
        titleContaining query: String
    ) async throws -> [LocalFavoriteRecord] {
        try await mapped { try await $0.searchLocalFavorites(titleContaining: query) }
    }

    public func upsertLocalFavorite(_ favorite: LocalFavoriteRecord) async throws {
        try await mapped { try await $0.upsertLocalFavorite(favorite) }
    }

    public func deleteLocalFavorite(gid: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteLocalFavorite(gid: gid) }
    }

    public func bookmarks() async throws -> [BookmarkRecord] {
        try await mapped { try await $0.bookmarks() }
    }

    public func upsertBookmark(_ bookmark: BookmarkRecord) async throws {
        try await mapped { try await $0.upsertBookmark(bookmark) }
    }

    public func deleteBookmark(gid: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteBookmark(gid: gid) }
    }

    public func savedSearches() async throws -> [SavedSearchRecord] {
        try await mapped { try await $0.savedSearches() }
    }

    public func upsertSavedSearch(_ search: SavedSearchRecord) async throws -> SavedSearchRecord {
        try await mapped { try await $0.upsertSavedSearch(search) }
    }

    public func deleteSavedSearch(id: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteSavedSearch(id: id) }
    }

    public func moveSavedSearch(from sourceIndex: Int, to destinationIndex: Int) async throws {
        try await mapped { try await $0.moveSavedSearch(from: sourceIndex, to: destinationIndex) }
    }

    public func filterRules(enabledOnly: Bool) async throws -> [FilterRuleRecord] {
        try await mapped { try await $0.filterRules(enabledOnly: enabledOnly) }
    }

    public func upsertFilterRule(_ rule: FilterRuleRecord) async throws -> FilterRuleRecord {
        try await mapped { try await $0.upsertFilterRule(rule) }
    }

    public func setFilterRule(id: Int64, isEnabled: Bool) async throws -> Bool {
        try await mapped { try await $0.setFilterRule(id: id, isEnabled: isEnabled) }
    }

    public func deleteFilterRule(id: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteFilterRule(id: id) }
    }

    public func blacklist() async throws -> [BlacklistRecord] {
        try await mapped { try await $0.blacklist() }
    }

    public func isBlacklisted(username: String) async throws -> Bool {
        try await mapped { try await $0.isBlacklisted(username: username) }
    }

    public func upsertBlacklistRecord(_ record: BlacklistRecord) async throws -> BlacklistRecord {
        try await mapped { try await $0.upsertBlacklistRecord(record) }
    }

    public func deleteBlacklistRecord(id: Int64) async throws -> Bool {
        try await mapped { try await $0.deleteBlacklistRecord(id: id) }
    }

    private func mapped<T: Sendable>(
        _ operation: @Sendable (DatabaseWriter) async throws -> T
    ) async throws -> T {
        do {
            return try await operation(writer)
        } catch let error as DatabaseError {
            throw error.appError
        }
    }
}
