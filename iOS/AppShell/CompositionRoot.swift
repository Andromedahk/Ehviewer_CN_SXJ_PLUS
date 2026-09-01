import Database
import Domain
import DownloadCore
import EHNetworking
import Features
import Foundation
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
    let localGalleries: any LocalGalleryLibrary
    let downloads: DownloadCoordinator
    let localTags: LocalGalleryTagService
    let remoteFiles: RemoteFileDownloadService
    let storage: StorageCoordinator
    let storageMigration: StorageMigrationCoordinator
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
        storage = StorageCoordinator(
            logger: logger,
            settings: settings,
            secureStorage: secureStorage
        )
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
        let readerPageNetwork = EHReaderPageNetwork(client: networking)
        let applicationSupportRoot = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let downloadRoot = applicationSupportRoot
            .appendingPathComponent("EhViewer", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        localTags = try LocalGalleryTagService(
            logger: logger,
            repository: dataStore,
            downloadRepository: dataStore,
            metadataRepository: EHGalleryTagMetadataRepository(client: networking),
            rootURL: downloadRoot,
            scheduleBackgroundWork: BackgroundDownloadTasks.scheduleLocalTags
        )
        downloads = DownloadCoordinator(
            logger: logger,
            pageNetwork: readerPageNetwork,
            repository: dataStore,
            maintenanceRepository: dataStore,
            galleryDetailRepository: galleryDetails,
            readerPageStore: readerPageStore,
            tagSynchronizer: localTags,
            smbStorage: storage.smb,
            rootURL: downloadRoot,
            requestHeaders: { [cookieStore] url in
                var headers = EHRequestHeaders.defaults
                if let cookie = cookieStore.requestHeader(for: url) {
                    headers["Cookie"] = cookie
                }
                return headers
            },
            scheduleBackgroundWork: BackgroundDownloadTasks.schedule
        )
        storageMigration = StorageMigrationCoordinator(
            repository: dataStore,
            synchronizer: downloads,
            smbStorage: storage.smb,
            localDownloadRoot: downloadRoot
        )
        reader = ReaderPipeline(
            logger: logger,
            pageNetwork: readerPageNetwork,
            pageStore: readerPageStore,
            progressStore: readerProgressStore,
            downloadSynchronizer: downloads
        )
        let localProgressStore = try DiskReaderProgressStore(
            rootURL: readerDirectories.progress.appendingPathComponent("Local", isDirectory: true)
        )
        let documentsRoot = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let managedLocalStorage = try ManagedLocalGalleryStorage(
            rootURL: documentsRoot
                .appendingPathComponent("EhViewer Downloads", isDirectory: true)
                .appendingPathComponent("Imported Archives", isDirectory: true)
        )
        localGalleries = LocalGalleryLibraryAdapter(
            storage: managedLocalStorage,
            readerPipeline: reader,
            progressStore: localProgressStore
        )
        remoteFiles = RemoteFileDownloadService()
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
            prefersOriginalImage: downloadConfiguration.downloadsOriginalImage,
            synchronizesDownloadsWhileReading: downloadConfiguration.synchronizesWhileReading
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
