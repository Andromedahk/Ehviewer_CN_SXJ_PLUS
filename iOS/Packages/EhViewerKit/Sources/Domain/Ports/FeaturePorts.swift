public enum PageAvailability: Sendable, Equatable {
    case unknown
    case remote
    case cached
    case unavailable
}

public struct DownloadIntent: Sendable, Equatable {
    public let resourceID: String
    public let priority: Int

    public init(resourceID: String, priority: Int = 0) {
        self.resourceID = resourceID
        self.priority = priority
    }
}

public protocol DownloadIntentSink: Sendable {
    func submit(_ intent: DownloadIntent) async throws
}

/// Cross-module bridge between ReaderCore and a persistent download engine.
///
/// ReaderCore remains independent from DownloadCore: it asks this port for completed formal pages,
/// lets the engine claim a missing page before starting foreground network work, and offers the
/// resulting cache bytes back for atomic adoption into the download library.
public protocol ReaderDownloadSynchronizing: Sendable {
    func pageForReading(
        gallery: Gallery,
        index: Int,
        synchronizeIfMissing: Bool
    ) async throws -> ReaderPageContent?

    func storePageFromReader(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload,
        synchronizeIfMissing: Bool
    ) async throws -> ReaderPageContent?

    func readerPageLoadDidFail(gallery: Gallery, index: Int) async
    func loadReadingProgress(gallery: Gallery) async -> SpiderInfo?
    func updateReadingProgress(_ progress: SpiderInfo, gallery: Gallery) async
    func readerSessionDidClose(gallery: Gallery) async
}
