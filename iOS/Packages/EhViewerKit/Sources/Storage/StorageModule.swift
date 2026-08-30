import Domain

public enum StorageModule {
    public static let name = "Storage"
}

/// Composition boundary for platform-backed storage services.
public actor StorageCoordinator {
    private let logger: any AppLogger

    public let settings: any SettingsStore
    public let secureStorage: any SecureStore
    public let galleryStorage: UnifiedGalleryStorage

    public init(
        logger: any AppLogger = NoopLogger(),
        settings: any SettingsStore = UserDefaultsSettingsStore(),
        secureStorage: any SecureStore = KeychainStore(),
        galleryStorage: UnifiedGalleryStorage = UnifiedGalleryStorage()
    ) {
        self.logger = logger
        self.settings = settings
        self.secureStorage = secureStorage
        self.galleryStorage = galleryStorage
    }

    public func prepareApplicationSupport() {
        logger.debug("Storage module is ready", metadata: [
            "settings": "user_defaults",
            "secure_storage": "keychain",
            "gallery_storage": "unified"
        ])
    }
}
