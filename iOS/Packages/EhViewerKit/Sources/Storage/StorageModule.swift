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
    /// Immutable, Sendable composition dependency that callers can wire without hopping actors.
    public nonisolated let smb: SMBStorageService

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
        smb = SMBStorageService(
            settings: settings,
            secureStorage: secureStorage,
            galleryStorage: galleryStorage
        )
    }

    public func prepareApplicationSupport() {
        logger.debug("Storage module is ready", metadata: [
            "settings": "user_defaults",
            "secure_storage": "keychain",
            "gallery_storage": "unified"
        ])
    }
}
