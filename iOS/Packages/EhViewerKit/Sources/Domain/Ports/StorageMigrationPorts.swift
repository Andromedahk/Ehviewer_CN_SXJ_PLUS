public protocol StorageMigrationControlling: Sendable {
    func restoreAfterLaunch() async
    func snapshot() async -> StorageMigrationSnapshot?
    func updates() async -> AsyncStream<StorageMigrationSnapshot?>
    func start(_ request: StorageMigrationRequest) async throws
    func pause() async
    func resume() async throws
    func cancel() async
    func skipFailedGallery() async throws
}

/// Keeps DownloadCore's queue manifest and SQLite directory binding aligned with a migration.
/// Repeating the switch is required to be safe after a process interruption.
public protocol DownloadStorageMigrationSynchronizing: Sendable {
    func prepareForStorageMigration() async
    func applyStorageMigrationBinding(
        gid: Int64,
        directoryName: String,
        smbProfileID: String?
    ) async throws
}
