import Domain

public enum DownloadCoreModule {
    public static let name = "DownloadCore"
}

public struct DownloadConfiguration: Sendable, Equatable {
    public let maxConcurrentTasks: Int
    public let preloadPageCount: Int
    public let paginatesList: Bool
    public let imageSize: String
    public let downloadsOriginalImage: Bool
    public let timeoutSeconds: Int?
    public let ordersPagesAscending: Bool
    public let synchronizesWhileReading: Bool

    public init(
        maxConcurrentTasks: Int = 3,
        preloadPageCount: Int = 2,
        paginatesList: Bool = true,
        imageSize: String = "automatic",
        downloadsOriginalImage: Bool = false,
        timeoutSeconds: Int? = 30,
        ordersPagesAscending: Bool = true,
        synchronizesWhileReading: Bool = true
    ) {
        self.maxConcurrentTasks = min(max(1, maxConcurrentTasks), 7)
        self.preloadPageCount = min(max(0, preloadPageCount), 10)
        self.paginatesList = paginatesList
        self.imageSize = imageSize
        self.downloadsOriginalImage = downloadsOriginalImage
        self.timeoutSeconds = timeoutSeconds.map { max(1, $0) }
        self.ordersPagesAscending = ordersPagesAscending
        self.synchronizesWhileReading = synchronizesWhileReading
    }
}

/// Placeholder for queue ownership, checkpoints, retries and background tasks.
public actor DownloadCoordinator: DownloadIntentSink {
    private let logger: any AppLogger
    private var configuration = DownloadConfiguration()

    public init(logger: any AppLogger = NoopLogger()) {
        self.logger = logger
    }

    public func submit(_ intent: DownloadIntent) async throws {
        logger.debug(
            "Download intent accepted by skeleton",
            metadata: ["resource": intent.resourceID, "priority": String(intent.priority)]
        )
    }

    public func apply(configuration: DownloadConfiguration) {
        self.configuration = configuration
        logger.debug("Download settings applied", metadata: [
            "concurrency": String(configuration.maxConcurrentTasks),
            "preload_pages": String(configuration.preloadPageCount)
        ])
    }

    public func currentConfiguration() -> DownloadConfiguration {
        configuration
    }
}
