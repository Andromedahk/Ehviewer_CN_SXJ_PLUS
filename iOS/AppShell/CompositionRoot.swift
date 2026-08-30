import Database
import Domain
import DownloadCore
import EHNetworking
import Features
import ReaderCore
import Storage

@MainActor
final class AppContainer {
    let logger: any AppLogger
    let settings: any SettingsStore
    let database: DatabaseWriter
    let dataStore: SQLiteDataStore
    let cookieStore: CookieStore
    let networking: EhAPIClient
    let galleryLists: EHGalleryListRepository
    let galleryDetails: EHGalleryDetailRepository
    let galleryServer: EHGalleryServerInteractionRepository
    let authentication: AuthenticationSession
    let webLogin: WebLoginCoordinator
    let reader: ReaderPipeline
    let readerPageStore: DiskReaderPageStore
    let readerProgressStore: DiskReaderProgressStore
    let downloads: DownloadCoordinator
    let remoteFiles: RemoteFileDownloadService
    let storage: StorageCoordinator
    let features: FeatureRuntime

    init(logger: any AppLogger) throws {
        self.logger = logger
        let database = try DatabaseWriter(
            url: DatabaseModule.applicationDatabaseURL(),
            logger: logger
        )
        self.database = database
        dataStore = SQLiteDataStore(writer: database)
        let cookieStore = CookieStore()
        let settings = UserDefaultsSettingsStore()
        let secureStorage = KeychainStore()
        self.settings = settings
        self.cookieStore = cookieStore
        networking = EhAPIClient(cookieStore: cookieStore, logger: logger)
        galleryLists = EHGalleryListRepository(client: networking)
        galleryDetails = EHGalleryDetailRepository(client: networking)
        galleryServer = EHGalleryServerInteractionRepository(client: networking)
        authentication = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStorage,
            settingsStore: settings,
            validator: EHSiteAuthenticationValidator(client: networking)
        )
        webLogin = WebLoginCoordinator(
            authentication: authentication,
            synchronizer: WebCookieSynchronizer(cookieStore: cookieStore)
        )
        let readerDirectories = try ReaderStorageDirectories.applicationDefault()
        let readerPageStore = try DiskReaderPageStore(rootURL: readerDirectories.pageCache)
        let readerProgressStore = try DiskReaderProgressStore(rootURL: readerDirectories.progress)
        self.readerPageStore = readerPageStore
        self.readerProgressStore = readerProgressStore
        reader = ReaderPipeline(
            logger: logger,
            pageNetwork: EHReaderPageNetwork(client: networking),
            pageStore: readerPageStore,
            progressStore: readerProgressStore
        )
        downloads = DownloadCoordinator(logger: logger)
        remoteFiles = RemoteFileDownloadService()
        storage = StorageCoordinator(
            logger: logger,
            settings: settings,
            secureStorage: secureStorage
        )
        features = FeatureRuntime(downloadSink: downloads)
    }

    func restoreAuthentication() async -> AuthenticationSnapshot {
        do {
            let snapshot = try await authentication.restore()
            if snapshot.isSignedIn {
                await webLogin.synchronizeFromSession()
            }
            logger.info("Authentication restoration finished", metadata: [
                "state": snapshot.state.rawValue,
                "site": String(snapshot.selectedSite.rawValue)
            ])
            return snapshot
        } catch {
            logger.warning("Authentication restoration requires retry")
            return await authentication.snapshot()
        }
    }

    func applyNetworkSettings(from appSettings: AppSettingsStore) async -> Bool {
        do {
            let effective = try appSettings.makeNetworkConfiguration()
            await networking.apply(
                configuration: effective.request,
                advancedConfiguration: effective.advanced
            )
            return true
        } catch {
            logger.warning("Stored network settings are invalid; using defaults")
            return false
        }
    }

    func applyFeatureSettings(from appSettings: AppSettingsStore) async {
        await reader.apply(configuration: appSettings.readerConfiguration)
        let downloadConfiguration = appSettings.downloadConfiguration
        await reader.applyLoadingConfiguration(
            prefetchPageCount: downloadConfiguration.preloadPageCount,
            prefersOriginalImage: downloadConfiguration.downloadsOriginalImage
        )
        await downloads.apply(configuration: downloadConfiguration)
    }
}

@MainActor
struct CompositionRoot {
    func makeContainer() throws -> AppContainer {
        try AppContainer(logger: OSLogLogger())
    }
}
