public protocol LocalGalleryArchiveControlling: Sendable {
    func restoreAfterLaunch() async
    func snapshot() async -> LocalGalleryArchiveSnapshot?
    func updates() async -> AsyncStream<LocalGalleryArchiveSnapshot?>
    func start() async throws
    func pause() async
    func resume() async throws
    func cancel() async
    func skipFailedGallery() async throws
}
