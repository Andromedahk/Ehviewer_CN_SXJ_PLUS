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
    let diagnostics: any DiagnosticLogManaging
    let appInfo: AppVersionInfo
    let versionChecker: any VersionChecking
    let cacheMaintenance: any CacheMaintenanceManaging
    let settings: any SettingsStore
    let biometricAuthenticator: any BiometricAuthenticating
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
    let nasIntegrity: NASIntegrityCoordinator
    let nasDeletionQueue: NASDeletionQueue
    let galleryArchive: LocalGalleryArchiveCoordinator
    let lanMigration: LANMigrationCoordinator
    let features: FeatureRuntime

    init(logger: any AppLogger, diagnostics: any DiagnosticLogManaging) throws {
        self.logger = logger
        self.diagnostics = diagnostics
        let bundle = Bundle.main
        let projectURL = URL(string: "https://github.com/Andromedahk/Ehviewer_CN_SXJ_PLUS")!
        let appInfo = AppVersionInfo(
            name: (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? "EhViewer",
            version: (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                ?? "0.1.0",
            build: (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1",
            bundleIdentifier: bundle.bundleIdentifier ?? "org.ehviewer.ios",
            distribution: DistributionChannel.detect(bundle: bundle),
            projectURL: projectURL,
            releasesURL: projectURL.appendingPathComponent("releases", isDirectory: true),
            issuesURL: projectURL.appendingPathComponent("issues", isDirectory: true),
            authorEmail: ""
        )
        self.appInfo = appInfo
        self.versionChecker = UpdateChecker(appInfo: appInfo)
        let applicationSupportRoot = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let applicationRoot = applicationSupportRoot
            .appendingPathComponent("EhViewer", isDirectory: true)
        try FileManager.default.createDirectory(
            at: applicationRoot,
            withIntermediateDirectories: true
        )
        let databaseURL = applicationRoot.appendingPathComponent("eh.db", isDirectory: false)
        let downloadRoot = applicationRoot.appendingPathComponent("Downloads", isDirectory: true)
        let lanMigrationRoot = applicationRoot
            .appendingPathComponent("LANMigration", isDirectory: true)
        try LANMigrationBootstrap.applyPendingImport(
            rootURL: lanMigrationRoot,
            databaseURL: databaseURL,
            downloadRoot: downloadRoot,
            validateDatabase: DatabaseModule.validateMigrationSnapshot
        )
        let database = try DatabaseWriter(
            url: databaseURL,
            logger: logger
        )
        self.database = database
        dataStore = SQLiteDataStore(writer: database)
        let cookieStore = CookieStore()
        let settings = UserDefaultsSettingsStore()
        let secureStorage = KeychainStore()
        self.settings = settings
        biometricAuthenticator = LocalBiometricAuthenticator()
        self.cookieStore = cookieStore
        let androidWiFiImporter = AndroidWiFiDataImporter(database: database)
        lanMigration = LANMigrationCoordinator(
            rootURL: lanMigrationRoot,
            downloadRoot: downloadRoot,
            settingsStore: settings,
            databaseExporter: { [database] destination in
                try await database.exportMigrationSnapshot(to: destination)
            },
            legacyDataImporter: { [androidWiFiImporter] dataType, payload in
                try await androidWiFiImporter.importFrame(dataType: dataType, payload: payload)
            },
            logger: logger
        )
        storage = StorageCoordinator(
            logger: logger,
            settings: settings,
            secureStorage: secureStorage
        )
        let userAgentStore = RequestUserAgentStore()
        networking = EhAPIClient(
            cookieStore: cookieStore,
            userAgentProvider: { [userAgentStore] in userAgentStore.value },
            logger: logger
        )
        galleryLists = EHGalleryListRepository(client: networking, diagnostics: diagnostics)
        galleryDetails = EHGalleryDetailRepository(client: networking, diagnostics: diagnostics)
        galleryServer = EHGalleryServerInteractionRepository(client: networking)
        authentication = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStorage,
            settingsStore: settings,
            validator: EHSiteAuthenticationValidator(client: networking)
        )
        webLogin = WebLoginCoordinator(
            authentication: authentication,
            synchronizer: WebCookieSynchronizer(cookieStore: cookieStore),
            updateUserAgent: { [userAgentStore] userAgent in
                _ = userAgentStore.update(userAgent)
            }
        )
        let readerDirectories = try ReaderStorageDirectories.applicationDefault()
        let readerPageStore = try DiskReaderPageStore(rootURL: readerDirectories.pageCache)
        let readerProgressStore = try DiskReaderProgressStore(rootURL: readerDirectories.progress)
        self.readerPageStore = readerPageStore
        self.readerProgressStore = readerProgressStore
        let readerPageNetwork = EHReaderPageNetwork(client: networking, diagnostics: diagnostics)
        cacheMaintenance = CacheMaintenanceService(
            networking: networking,
            readerCacheRoots: [readerDirectories.pageCache]
        )
        let documentsRoot = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        nasDeletionQueue = NASDeletionQueue(
            smbStorage: storage.smb,
            stateRoot: downloadRoot.appendingPathComponent(".NASDeletionQueue", isDirectory: true),
            scheduleBackgroundWork: BackgroundDownloadTasks.scheduleNASDeletion
        )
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
            nasDeletionQueue: nasDeletionQueue,
            rootURL: downloadRoot,
            requestHeaders: { [cookieStore, userAgentStore] url in
                var headers = EHRequestHeaders.defaults
                headers["User-Agent"] = userAgentStore.value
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
        nasIntegrity = NASIntegrityCoordinator(
            repository: dataStore,
            downloadRepairer: downloads,
            detailRepository: galleryDetails,
            smbStorage: storage.smb,
            deletionQueue: nasDeletionQueue,
            localDownloadRoot: downloadRoot
        )
        galleryArchive = LocalGalleryArchiveCoordinator(
            repository: dataStore,
            localDownloadRoot: downloadRoot,
            destinationRoot: documentsRoot
                .appendingPathComponent("EhViewer Downloads", isDirectory: true)
                .appendingPathComponent("Gallery Archives", isDirectory: true)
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
        let diagnostics = try FileDiagnosticStore.applicationDefault()
        return try AppContainer(
            logger: OSLogLogger(diagnosticSink: diagnostics),
            diagnostics: diagnostics
        )
    }
}
