import Domain

public enum ReaderCoreModule {
    public static let name = "ReaderCore"
}

public struct ReaderConfiguration: Sendable, Equatable {
    public let rotation: String
    public let direction: String
    public let scaling: String
    public let startPosition: String
    public let autoPageWaitSeconds: Int
    public let keepScreenOn: Bool
    public let showsClock: Bool
    public let showsProgress: Bool
    public let showsBattery: Bool
    public let pageInterval: Double
    public let usesVolumeKeys: Bool
    public let reversesControls: Bool
    public let fullscreen: Bool
    public let brightness: Double

    public init(
        rotation: String = "system",
        direction: String = "rightToLeft",
        scaling: String = "smart",
        startPosition: String = "remember",
        autoPageWaitSeconds: Int = 0,
        keepScreenOn: Bool = true,
        showsClock: Bool = false,
        showsProgress: Bool = true,
        showsBattery: Bool = true,
        pageInterval: Double = 0,
        usesVolumeKeys: Bool = false,
        reversesControls: Bool = false,
        fullscreen: Bool = false,
        brightness: Double = 0.5
    ) {
        self.rotation = rotation
        self.direction = direction
        self.scaling = scaling
        self.startPosition = startPosition
        self.autoPageWaitSeconds = min(max(0, autoPageWaitSeconds), 60)
        self.keepScreenOn = keepScreenOn
        self.showsClock = showsClock
        self.showsProgress = showsProgress
        self.showsBattery = showsBattery
        self.pageInterval = min(max(0, pageInterval), 5)
        self.usesVolumeKeys = usesVolumeKeys
        self.reversesControls = reversesControls
        self.fullscreen = fullscreen
        self.brightness = min(max(0, brightness), 1)
    }
}

/// Composition-facing owner for reader preferences and per-gallery session construction.
public actor ReaderPipeline {
    private let logger: any AppLogger
    private var configuration = ReaderConfiguration()
    private var sessionConfiguration = ReaderSessionConfiguration()
    private let pageNetwork: (any ReaderPageNetwork)?
    private let pageStore: (any ReaderPageStore)?
    private let progressStore: (any ReaderProgressStore)?

    public init(
        logger: any AppLogger = NoopLogger(),
        pageNetwork: (any ReaderPageNetwork)? = nil,
        pageStore: (any ReaderPageStore)? = nil,
        progressStore: (any ReaderProgressStore)? = nil
    ) {
        self.logger = logger
        self.pageNetwork = pageNetwork
        self.pageStore = pageStore
        self.progressStore = progressStore
    }

    public func prepare() {
        logger.debug("Reader module is ready")
    }

    public func apply(configuration: ReaderConfiguration) {
        self.configuration = configuration
        logger.debug("Reader settings applied", metadata: [
            "direction": configuration.direction,
            "scaling": configuration.scaling
        ])
    }

    public func currentConfiguration() -> ReaderConfiguration {
        configuration
    }

    public func applyLoadingConfiguration(
        prefetchPageCount: Int,
        prefersOriginalImage: Bool
    ) {
        sessionConfiguration = ReaderSessionConfiguration(
            prefetchPageCount: prefetchPageCount,
            prefersOriginalImage: prefersOriginalImage
        )
    }

    public func makeSession(
        for gallery: Gallery,
        pageStore pageStoreOverride: (any ReaderPageStore)? = nil,
        progressStore progressStoreOverride: (any ReaderProgressStore)? = nil
    ) throws -> ReaderSession {
        guard let pageNetwork,
              let effectiveProgressStore = progressStoreOverride ?? progressStore,
              let effectivePageStore = pageStoreOverride ?? pageStore else {
            throw AppError.unsupported(.remoteStorage)
        }
        return ReaderSession(
            gallery: gallery,
            network: pageNetwork,
            pageStore: effectivePageStore,
            progressStore: effectiveProgressStore,
            configuration: sessionConfiguration
        )
    }
}
