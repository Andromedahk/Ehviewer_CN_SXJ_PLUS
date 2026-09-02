import Domain
import Foundation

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
        synchronizesWhileReading: Bool = false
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

/// Persistent gallery queue coordinating page resolution with background URLSession transfers.
public actor DownloadCoordinator: DownloadIntentSink, GalleryDownloadControlling,
    DownloadMaintenanceControlling, ReaderDownloadSynchronizing,
    DownloadStorageMigrationSynchronizing, NASIntegrityDownloadRepairing {
    private let logger: any AppLogger
    private let pageNetwork: (any ReaderPageNetwork)?
    private let repository: (any DownloadRepository)?
    private let maintenanceRepository: (any DownloadMaintenanceRepository)?
    private let galleryDetailRepository: (any GalleryDetailRepository)?
    private let readerPageStore: (any ReaderPageStore)?
    private let tagSynchronizer: (any DownloadTagSynchronizing)?
    private let smbStorage: (any SMBDownloadStorageBackend)?
    private let nasDeletionQueue: (any NASDeletionQueueing)?
    private let transport: any BackgroundPageTransport
    private let fileStore: GalleryDownloadFileStore
    private let requestHeaders: @Sendable (URL) -> [String: String]
    private let scheduleBackgroundWork: @Sendable () -> Void
    private let maximumPageAttempts: Int

    private var configuration = DownloadConfiguration()
    private var checkpoints: [Int64: GalleryDownloadCheckpoint] = [:]
    private var activeTransfers: [Int: DownloadJobID] = [:]
    private var ignoredTaskIdentifiers: Set<Int> = []
    private var preparationTasks: [DownloadJobID: Task<Void, Never>] = [:]
    private var retryWakeupTask: Task<Void, Never>?
    private var storageCommitTasks: [Int64: Task<Void, Never>] = [:]
    private var eventTask: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<[GalleryDownloadSnapshot]>.Continuation] = [:]
    private var progressPersistence: [DownloadJobID: (bytes: Int64, date: Date)] = [:]
    private var readerClaims: Set<DownloadJobID> = []
    private var isSchedulingSuspended = false
    private var isRestored = false
    private var restorationTask: Task<Void, Error>?

    public init(
        logger: any AppLogger = NoopLogger(),
        pageNetwork: (any ReaderPageNetwork)? = nil,
        repository: (any DownloadRepository)? = nil,
        maintenanceRepository: (any DownloadMaintenanceRepository)? = nil,
        galleryDetailRepository: (any GalleryDetailRepository)? = nil,
        readerPageStore: (any ReaderPageStore)? = nil,
        tagSynchronizer: (any DownloadTagSynchronizing)? = nil,
        smbStorage: (any SMBDownloadStorageBackend)? = nil,
        nasDeletionQueue: (any NASDeletionQueueing)? = nil,
        rootURL: URL? = nil,
        transport: (any BackgroundPageTransport)? = nil,
        requestHeaders: @escaping @Sendable (URL) -> [String: String] = { _ in [:] },
        scheduleBackgroundWork: @escaping @Sendable () -> Void = {},
        maximumPageAttempts: Int = 3
    ) {
        self.logger = logger
        self.pageNetwork = pageNetwork
        self.repository = repository
        self.maintenanceRepository = maintenanceRepository
        self.galleryDetailRepository = galleryDetailRepository
        self.readerPageStore = readerPageStore
        self.tagSynchronizer = tagSynchronizer
        self.smbStorage = smbStorage
        self.nasDeletionQueue = nasDeletionQueue
        self.requestHeaders = requestHeaders
        self.scheduleBackgroundWork = scheduleBackgroundWork
        self.maximumPageAttempts = min(max(1, maximumPageAttempts), 10)

        let effectiveRoot = rootURL ?? Self.defaultRootURL()
        do {
            let fileStore = try GalleryDownloadFileStore(rootURL: effectiveRoot)
            self.fileStore = fileStore
            self.transport = transport ?? URLSessionBackgroundPageTransport(
                stagingRoot: fileStore.stagingRoot
            )
        } catch {
            preconditionFailure("Unable to initialize download storage: \(error)")
        }
    }

    public func submit(_ intent: DownloadIntent) async throws {
        logger.debug(
            "Generic download intent accepted",
            metadata: ["resource": intent.resourceID, "priority": String(intent.priority)]
        )
    }

    public func apply(configuration: DownloadConfiguration) async {
        self.configuration = configuration
        logger.debug("Download settings applied", metadata: [
            "concurrency": String(configuration.maxConcurrentTasks),
            "preload_pages": String(configuration.preloadPageCount)
        ])
        if (try? await restoreIfNeeded()) != nil {
            pump()
        }
    }

    public func currentConfiguration() -> DownloadConfiguration {
        configuration
    }

    public func enqueue(gallery: Gallery, priority: Int = 0) async throws {
        try await restoreIfNeeded()
        guard gallery.gid >= 0,
              let token = gallery.token, !token.isEmpty,
              gallery.pages > 0 else {
            throw AppError.file(.invalidFormat)
        }

        let now = Date()
        let selectedStorageProfileID = await smbStorage?.selectedSMBProfileID()
        let storedBinding = try? await repository?.directoryBinding(gid: gallery.gid)
        let directoryName = try await fileStore.prepareGallery(
            gallery,
            preferredDirectoryName: checkpoints[gallery.gid]?.directoryName
                ?? storedBinding?.directoryName,
            migratesLegacyName: storedBinding?.storageType
                != DownloadDirectoryBinding.smbStorageType
        )
        if var existing = checkpoints[gallery.gid] {
            existing.gallery = gallery
            existing.directoryName = directoryName
            existing.gallery.token = token
            existing.priority = priority
            if existing.pages.count != gallery.pages {
                existing.pages = Self.resizedPages(existing.pages, count: gallery.pages)
            }
            if existing.phase == .failed {
                for index in existing.pages.indices where existing.pages[index].phase == .failed {
                    existing.pages[index].phase = .pending
                    existing.pages[index].attempts = 0
                    existing.pages[index].lastFailure = nil
                    existing.pages[index].nextRetryAt = nil
                }
            }
            if existing.phase != .finished { existing.phase = .queued }
            existing.readerSynchronized = false
            existing.lastFailure = nil
            existing.updatedAt = now
            checkpoints[gallery.gid] = existing
        } else {
            checkpoints[gallery.gid] = GalleryDownloadCheckpoint(
                gallery: gallery,
                directoryName: directoryName,
                phase: .queued,
                priority: priority,
                prefersOriginalImage: configuration.downloadsOriginalImage,
                createdAt: now,
                updatedAt: now,
                pages: (0..<gallery.pages).map { DownloadPageCheckpoint(index: $0) },
                readerSynchronized: false,
                storageProfileID: selectedStorageProfileID,
                storageCommitted: selectedStorageProfileID == nil
            )
        }
        try await persistState()
        try? await persistRepository(gid: gallery.gid)
        await tagSynchronizer?.saveTags(for: gallery, groups: [])
        publish()
        scheduleBackgroundWork()
        pump()
    }

    public func pause(gid: Int64) async {
        guard (try? await restoreIfNeeded()) != nil,
              var checkpoint = checkpoints[gid],
              checkpoint.phase != .finished else { return }
        checkpoint.phase = .paused
        checkpoint.updatedAt = Date()
        checkpoints[gid] = checkpoint

        if let commitTask = storageCommitTasks.removeValue(forKey: gid) {
            commitTask.cancel()
            await commitTask.value
        }

        let preparing = preparationTasks.keys.filter { $0.gid == gid }
        for job in preparing {
            preparationTasks.removeValue(forKey: job)?.cancel()
            updatePage(job) { page in
                page.phase = .pending
                page.nextRetryAt = nil
            }
        }

        let transfers = activeTransfers.filter { $0.value.gid == gid }
        for (taskIdentifier, job) in transfers {
            let resumeData = await transport.pause(taskIdentifier: taskIdentifier)
            activeTransfers.removeValue(forKey: taskIdentifier)
            updatePage(job) { page in
                page.phase = .pending
                page.resumeData = resumeData ?? page.resumeData
                page.nextRetryAt = nil
            }
        }
        try? await persistState()
        try? await persistRepository(gid: gid)
        publish()
        pump()
    }

    public func resume(gid: Int64) async throws {
        try await restoreIfNeeded()
        guard var checkpoint = checkpoints[gid] else { throw AppError.file(.notFound) }
        guard checkpoint.phase != .finished else { return }
        if checkpoint.phase == .failed {
            for index in checkpoint.pages.indices where checkpoint.pages[index].phase == .failed {
                checkpoint.pages[index].phase = .pending
                checkpoint.pages[index].attempts = 0
                checkpoint.pages[index].lastFailure = nil
                checkpoint.pages[index].nextRetryAt = nil
            }
        }
        checkpoint.phase = .queued
        checkpoint.readerSynchronized = false
        checkpoint.lastFailure = nil
        checkpoint.updatedAt = Date()
        updateCompletionPhase(&checkpoint)
        checkpoints[gid] = checkpoint
        try await persistState()
        try? await persistRepository(gid: gid)
        publish()
        scheduleBackgroundWork()
        pump()
    }

    public func retry(gid: Int64) async throws {
        try await restoreIfNeeded()
        guard var checkpoint = checkpoints[gid] else { throw AppError.file(.notFound) }
        for index in checkpoint.pages.indices where checkpoint.pages[index].phase != .completed {
            checkpoint.pages[index].phase = .pending
            checkpoint.pages[index].attempts = 0
            checkpoint.pages[index].receivedBytes = 0
            checkpoint.pages[index].expectedBytes = nil
            checkpoint.pages[index].resumeData = nil
            checkpoint.pages[index].lastFailure = nil
            checkpoint.pages[index].nextRetryAt = nil
        }
        checkpoint.phase = .queued
        checkpoint.readerSynchronized = false
        checkpoint.lastFailure = nil
        checkpoint.updatedAt = Date()
        updateCompletionPhase(&checkpoint)
        checkpoints[gid] = checkpoint
        try await persistState()
        try? await persistRepository(gid: gid)
        publish()
        scheduleBackgroundWork()
        pump()
    }

    public func delete(gid: Int64) async throws {
        try await restoreIfNeeded()

        if let commitTask = storageCommitTasks.removeValue(forKey: gid) {
            commitTask.cancel()
            await commitTask.value
        }

        let checkpoint = checkpoints[gid]
        let binding: DownloadDirectoryBinding?
        let storedDownload: DownloadInfo?
        if let repository {
            binding = try? await repository.directoryBinding(gid: gid)
            storedDownload = try? await repository.download(gid: gid)
        } else {
            binding = nil
            storedDownload = nil
        }
        let boundProfileID = binding.flatMap {
            $0.storageType == DownloadDirectoryBinding.smbStorageType ? $0.storageProfileID : nil
        }
        if let profileID = checkpoint?.storageProfileID ?? boundProfileID {
            let defaultDirectoryName: String
            if let storedName = checkpoint?.directoryName {
                defaultDirectoryName = storedName
            } else {
                defaultDirectoryName = await fileStore.galleryDirectoryName(gid)
            }
            let directoryName = binding?.directoryName ?? defaultDirectoryName
            if let nasDeletionQueue {
                // The durable request must exist before local metadata or the SQLite binding is
                // removed, otherwise an offline NAS directory would become unreachable garbage.
                try await nasDeletionQueue.enqueue(NASDeletionRequest(
                    galleryID: gid,
                    title: checkpoint?.gallery.title ?? storedDownload?.title,
                    profileID: profileID,
                    directoryName: directoryName
                ))
            } else if let smbStorage {
                try await smbStorage.deleteDownload(
                    galleryID: gid,
                    directoryName: directoryName,
                    profileID: profileID
                )
            }
        }

        let preparing = preparationTasks.keys.filter { $0.gid == gid }
        for job in preparing {
            preparationTasks.removeValue(forKey: job)?.cancel()
            updatePage(job) { $0.phase = .pending }
        }

        let transfers = activeTransfers.filter { $0.value.gid == gid }
        for (taskIdentifier, job) in transfers {
            ignoredTaskIdentifiers.insert(taskIdentifier)
            await transport.cancel(taskIdentifier: taskIdentifier)
            activeTransfers.removeValue(forKey: taskIdentifier)
            progressPersistence.removeValue(forKey: job)
        }

        // Delete the files before forgetting the checkpoint so a failed filesystem operation
        // leaves the item visible and recoverable in the queue.
        try await fileStore.deleteGallery(gid: gid)
        if let repository {
            _ = try await repository.deleteDownload(gid: gid, deleteDirectoryBinding: true)
        }
        checkpoints.removeValue(forKey: gid)
        readerClaims = readerClaims.filter { $0.gid != gid }
        try await persistState()
        publish()
        pump()
    }

    public func pauseAll() async {
        guard (try? await restoreIfNeeded()) != nil else { return }
        let gids = checkpoints.values
            .filter { $0.phase != .finished && $0.phase != .paused }
            .map(\.gallery.gid)
        for gid in gids { await pause(gid: gid) }
    }

    public func prepareForStorageMigration() async {
        await pauseAll()
    }

    public func applyStorageMigrationBinding(
        gid: Int64,
        directoryName: String,
        smbProfileID: String?
    ) async throws {
        try await restoreIfNeeded()
        guard let repository else { throw AppError.unsupported(.backgroundExecution) }
        let storageType = smbProfileID == nil
            ? DownloadDirectoryBinding.localStorageType
            : DownloadDirectoryBinding.smbStorageType
        try await repository.upsertDirectoryBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: directoryName,
            storageType: storageType,
            storageProfileID: smbProfileID
        ))
        if var checkpoint = checkpoints[gid] {
            checkpoint.directoryName = directoryName
            checkpoint.storageProfileID = smbProfileID
            checkpoint.storageCommitted = true
            checkpoint.phase = .finished
            checkpoint.lastFailure = nil
            checkpoint.updatedAt = Date()
            checkpoints[gid] = checkpoint
            try await persistState()
            publish()
        }
        try await fileStore.saveStorageBindingManifest(
            directoryName: directoryName,
            storageType: storageType,
            profileID: smbProfileID
        )
    }

    public func removeDownloadForNASIntegrity(gid: Int64) async throws {
        try await restoreIfNeeded()
        await cancelActiveWorkForIntegrityRepair(gid: gid)
        try await fileStore.deleteGallery(gid: gid)
        if let repository {
            _ = try await repository.deleteDownload(gid: gid, deleteDirectoryBinding: true)
        }
        checkpoints.removeValue(forKey: gid)
        readerClaims = readerClaims.filter { $0.gid != gid }
        try await persistState()
        publish()
        pump()
    }

    public func redownloadForNASIntegrity(
        gallery: Gallery,
        smbProfileID: String
    ) async throws {
        try await restoreIfNeeded()
        guard gallery.gid >= 0,
              let token = gallery.token, !token.isEmpty,
              gallery.pages > 0,
              !smbProfileID.isEmpty else {
            throw AppError.file(.invalidFormat)
        }
        await cancelActiveWorkForIntegrityRepair(gid: gallery.gid)
        try await fileStore.removePageFiles(gid: gallery.gid)

        let now = Date()
        let previous = checkpoints[gallery.gid]
        var normalizedGallery = gallery
        normalizedGallery.token = token
        let storedBinding = try? await repository?.directoryBinding(gid: gallery.gid)
        let directoryName = try await fileStore.prepareGallery(
            normalizedGallery,
            preferredDirectoryName: previous?.directoryName
                ?? storedBinding?.directoryName
        )
        let checkpoint = GalleryDownloadCheckpoint(
            gallery: normalizedGallery,
            directoryName: directoryName,
            phase: .queued,
            priority: previous?.priority ?? 0,
            prefersOriginalImage: previous?.prefersOriginalImage
                ?? configuration.downloadsOriginalImage,
            createdAt: previous?.createdAt ?? now,
            updatedAt: now,
            pages: (0..<gallery.pages).map { DownloadPageCheckpoint(index: $0) },
            readerSynchronized: false,
            storageProfileID: smbProfileID,
            storageCommitted: false
        )
        checkpoints[gallery.gid] = checkpoint
        try await fileStore.saveSpiderInfo(for: checkpoint)
        try await persistState()
        try await persistRepository(gid: gallery.gid)
        await tagSynchronizer?.saveTags(for: normalizedGallery, groups: [])
        publish()
        scheduleBackgroundWork()
        pump()
    }

    public func resumeAll() async {
        guard (try? await restoreIfNeeded()) != nil else { return }
        let gids = checkpoints.values.filter { $0.phase == .paused }.map(\.gallery.gid)
        for gid in gids { try? await resume(gid: gid) }
    }

    public func snapshots() async -> [GalleryDownloadSnapshot] {
        guard (try? await restoreIfNeeded()) != nil else { return [] }
        return snapshotValues()
    }

    public func updates() async -> AsyncStream<[GalleryDownloadSnapshot]> {
        _ = try? await restoreIfNeeded()
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<[GalleryDownloadSnapshot]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(snapshotValues())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func performBackgroundMaintenance() async -> Bool {
        isSchedulingSuspended = false
        do {
            try await restoreIfNeeded()
            pump()
            // Keep the BGProcessingTask alive until the currently available slots have been
            // converted into system-owned background URLSession tasks. Once those tasks exist,
            // Foundation can continue them after the process is suspended.
            while !preparationTasks.isEmpty || !storageCommitTasks.isEmpty {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(100))
            }
            await suspendScheduling()
            return true
        } catch {
            await suspendScheduling()
            return false
        }
    }

    /// Stops foreground-only token resolution while leaving already-created background transfers
    /// under URLSession ownership.
    public func suspendScheduling() async {
        isSchedulingSuspended = true
        guard (try? await restoreIfNeeded()) != nil else { return }
        for (job, task) in preparationTasks {
            task.cancel()
            updatePage(job) { $0.phase = .pending }
        }
        preparationTasks.removeAll()
        for (gid, task) in storageCommitTasks {
            task.cancel()
            if var checkpoint = checkpoints[gid], checkpoint.phase == .committing {
                checkpoint.phase = .queued
                checkpoint.updatedAt = Date()
                checkpoints[gid] = checkpoint
            }
        }
        storageCommitTasks.removeAll()
        try? await persistState()
        publish()
        if hasPendingWork { scheduleBackgroundWork() }
    }

    /// Re-enables foreground token resolution after the scene becomes active or BGTask grants a
    /// new execution window. Existing URLSession transfers remain attached throughout the switch.
    public func resumeScheduling() async {
        isSchedulingSuspended = false
        guard (try? await restoreIfNeeded()) != nil else { return }
        pump()
    }

    // MARK: Download storage recovery and cleanup

    public func inspectDownloadStorage() async throws -> DownloadMaintenanceReport {
        try await restoreIfNeeded()
        return try await makeMaintenanceReport()
    }

    public func restoreMissingDownloads() async throws -> DownloadMaintenanceResult {
        try await restoreIfNeeded()
        guard let maintenanceRepository else {
            throw AppError.unsupported(.backgroundExecution)
        }
        var downloadsByID = Dictionary(
            uniqueKeysWithValues: try await maintenanceRepository
                .maintenanceDownloads().map { ($0.gid, $0) }
        )
        let entries = try await fileStore.inventory()
        var entriesByID: [Int64: GalleryDownloadDiskEntry] = [:]
        for entry in entries {
            guard let gid = entry.gid else { continue }
            if entriesByID[gid] == nil || entry.metadataState == .valid {
                entriesByID[gid] = entry
            }
        }
        let candidateIDs = Set(checkpoints.keys).union(entriesByID.keys).subtracting(downloadsByID.keys)
        var changedCount = 0

        for gid in candidateIDs.sorted() {
            try Task.checkCancellation()
            var checkpoint = checkpoints[gid]
            var directoryName = checkpoints[gid]?.directoryName ?? String(gid)
            if checkpoint == nil, let entry = entriesByID[gid], let spiderInfo = entry.spiderInfo {
                var gallery = Gallery(gid: gid)
                gallery.token = spiderInfo.token
                gallery.title = "已恢复图库 \(gid)"
                gallery.pages = spiderInfo.pages
                if let token = spiderInfo.token,
                   let detail = try? await galleryDetailRepository?.fetchGalleryDetail(
                       gid: gid,
                       token: token,
                       forceRefresh: true
                   ), detail.gid == gid {
                    gallery = detail.gallery
                    gallery.pages = max(gallery.pages, spiderInfo.pages)
                }
                directoryName = try await fileStore.normalizeDirectory(entry, gallery: gallery)
                let completed = await fileStore.completedPageIndices(for: gallery)
                let pageCount = max(1, gallery.pages)
                let pages = (0..<pageCount).map { index in
                    DownloadPageCheckpoint(
                        index: index,
                        phase: completed.contains(index) ? .completed : .pending
                    )
                }
                let isFinished = completed == Set(0..<pageCount)
                checkpoint = GalleryDownloadCheckpoint(
                    gallery: gallery,
                    directoryName: directoryName,
                    phase: isFinished ? .finished : .paused,
                    priority: 0,
                    prefersOriginalImage: configuration.downloadsOriginalImage,
                    createdAt: Date(),
                    updatedAt: Date(),
                    pages: pages,
                    pageTokens: spiderInfo.pageTokens,
                    previewPageCount: max(0, spiderInfo.previewPages),
                    previewPerPage: max(0, spiderInfo.previewPerPage),
                    readerSynchronized: !isFinished,
                    readerStartPage: spiderInfo.startPage
                )
            } else if let entry = entriesByID[gid], let checkpoint {
                directoryName = try await fileStore.normalizeDirectory(
                    entry,
                    gallery: checkpoint.gallery
                )
            }

            guard var checkpoint else { continue }
            checkpoint.gallery.gid = gid
            checkpoint.directoryName = directoryName
            checkpoint.updatedAt = Date()
            checkpoints[gid] = checkpoint
            try await persistState()
            try? await fileStore.saveSpiderInfo(for: checkpoint)

            var download = downloadInfo(from: checkpoint)
            if let existing = downloadsByID[gid] {
                download.label = existing.label
                download.archiveUri = existing.archiveUri
            }
            try await maintenanceRepository.restoreDownload(
                download,
                directoryBinding: DownloadDirectoryBinding(
                    gid: gid,
                    directoryName: directoryName,
                    storageType: DownloadDirectoryBinding.localStorageType
                )
            )
            downloadsByID[gid] = download
            await tagSynchronizer?.saveTags(for: checkpoint.gallery, groups: [])
            changedCount += 1
        }
        publish()
        return DownloadMaintenanceResult(
            action: .restoreMissingItems,
            changedCount: changedCount,
            report: try await makeMaintenanceReport()
        )
    }

    public func cleanRedundantDownloads() async throws -> DownloadMaintenanceResult {
        try await restoreIfNeeded()
        guard let maintenanceRepository else {
            throw AppError.unsupported(.backgroundExecution)
        }
        let downloads = try await maintenanceRepository.maintenanceDownloads()
        let knownIDs = Set(downloads.map(\.gid)).union(checkpoints.keys)
        let entries = try await fileStore.inventory()
        // Readable metadata is recoverable, not redundant. It must be restored or explicitly
        // deleted from the download list before this cleanup is allowed to remove it.
        let redundant = entries.filter { entry in
            guard let gid = entry.gid else { return false }
            return !knownIDs.contains(gid) && entry.metadataState != .valid
        }
        try await fileStore.deleteRedundantDirectories(named: redundant.map(\.directoryName))

        let existingDownloadIDs = Set(downloads.map(\.gid))
        let bindings = try await maintenanceRepository.maintenanceDirectoryBindings()
        for binding in bindings where !existingDownloadIDs.contains(binding.gid) {
            _ = try await maintenanceRepository.deleteMaintenanceDirectoryBinding(gid: binding.gid)
        }
        return DownloadMaintenanceResult(
            action: .cleanRedundantDirectories,
            changedCount: redundant.count,
            report: try await makeMaintenanceReport()
        )
    }

    public func repairInvalidDownloads() async throws -> DownloadMaintenanceResult {
        try await restoreIfNeeded()
        guard let maintenanceRepository else {
            throw AppError.unsupported(.backgroundExecution)
        }
        let report = try await makeMaintenanceReport()
        var repairedIDs: Set<Int64> = []
        var checkpointChanged = false

        for issue in report.issues {
            try Task.checkCancellation()
            guard let gid = issue.gid else { continue }
            switch issue.kind {
            case .inconsistentPageCount:
                await pauseForMaintenance(gid: gid)
                if var checkpoint = checkpoints[gid] {
                    for index in checkpoint.pages.indices {
                        checkpoint.pages[index].phase = .pending
                        checkpoint.pages[index].attempts = 0
                        checkpoint.pages[index].receivedBytes = 0
                        checkpoint.pages[index].expectedBytes = nil
                        checkpoint.pages[index].resumeData = nil
                        checkpoint.pages[index].fileExtension = nil
                        checkpoint.pages[index].lastFailure = nil
                        checkpoint.pages[index].nextRetryAt = nil
                    }
                    checkpoint.phase = .paused
                    checkpoint.lastFailure = nil
                    checkpoint.updatedAt = Date()
                    checkpoints[gid] = checkpoint
                    checkpointChanged = true
                    try await persistState()
                }
                _ = try await maintenanceRepository.updateDownloadState(gid: gid, state: .none)
                try await fileStore.removePageFiles(gid: gid)
                repairedIDs.insert(gid)

            case .invalidMetadata:
                if let checkpoint = checkpoints[gid] {
                    try await fileStore.saveSpiderInfo(for: checkpoint)
                } else {
                    await pauseForMaintenance(gid: gid)
                    _ = try await maintenanceRepository.updateDownloadState(gid: gid, state: .none)
                    try await fileStore.removePageFiles(gid: gid)
                }
                repairedIDs.insert(gid)

            case .missingDirectory:
                await pauseForMaintenance(gid: gid)
                if var checkpoint = checkpoints[gid] {
                    for index in checkpoint.pages.indices where checkpoint.pages[index].phase == .completed {
                        checkpoint.pages[index].phase = .pending
                        checkpoint.pages[index].receivedBytes = 0
                        checkpoint.pages[index].expectedBytes = nil
                        checkpoint.pages[index].fileExtension = nil
                    }
                    checkpoint.phase = .paused
                    checkpoint.updatedAt = Date()
                    checkpoints[gid] = checkpoint
                    checkpointChanged = true
                    try await persistState()
                }
                _ = try await maintenanceRepository.updateDownloadState(gid: gid, state: .none)
                repairedIDs.insert(gid)

            case .interruptedDownload:
                if checkpoints[gid] != nil {
                    try await persistRepository(gid: gid)
                } else {
                    _ = try await maintenanceRepository.updateDownloadState(gid: gid, state: .none)
                }
                repairedIDs.insert(gid)

            case .missingDownloadItem, .redundantDirectory, .directoryBindingMismatch:
                continue
            }
        }
        if checkpointChanged { try await persistState() }
        publish()
        return DownloadMaintenanceResult(
            action: .repairInvalidDownloads,
            changedCount: repairedIDs.count,
            report: try await makeMaintenanceReport()
        )
    }

    public func repairDownloadDirectoryBindings() async throws -> DownloadMaintenanceResult {
        try await restoreIfNeeded()
        guard let maintenanceRepository else {
            throw AppError.unsupported(.backgroundExecution)
        }
        let downloads = try await maintenanceRepository.maintenanceDownloads()
        let bindings = Dictionary(
            uniqueKeysWithValues: try await maintenanceRepository
                .maintenanceDirectoryBindings().map { ($0.gid, $0) }
        )
        let entries = try await fileStore.inventory()
        var entriesByID: [Int64: GalleryDownloadDiskEntry] = [:]
        for entry in entries {
            guard let gid = entry.gid else { continue }
            if entriesByID[gid] == nil || entry.metadataState == .valid {
                entriesByID[gid] = entry
            }
        }
        var changedCount = 0
        for download in downloads {
            try Task.checkCancellation()
            if bindings[download.gid]?.storageType == DownloadDirectoryBinding.smbStorageType {
                continue
            }
            guard let entry = entriesByID[download.gid] else { continue }
            let canonicalName = try await fileStore.normalizeDirectory(
                entry,
                gallery: download.gallery
            )
            let existing = bindings[download.gid]
            guard existing?.directoryName != canonicalName
                || existing?.storageType != DownloadDirectoryBinding.localStorageType else { continue }
            try await maintenanceRepository.restoreDownload(
                download,
                directoryBinding: DownloadDirectoryBinding(
                    gid: download.gid,
                    directoryName: canonicalName,
                    storageType: DownloadDirectoryBinding.localStorageType
                )
            )
            changedCount += 1
        }

        let downloadIDs = Set(downloads.map(\.gid))
        for binding in bindings.values where !downloadIDs.contains(binding.gid) {
            if try await maintenanceRepository.deleteMaintenanceDirectoryBinding(gid: binding.gid) {
                changedCount += 1
            }
        }
        return DownloadMaintenanceResult(
            action: .repairDirectoryBindings,
            changedCount: changedCount,
            report: try await makeMaintenanceReport()
        )
    }

    public func pageForReading(
        gallery: Gallery,
        index: Int,
        synchronizeIfMissing: Bool
    ) async throws -> ReaderPageContent? {
        try await restoreIfNeeded()
        try Self.validateReaderRequest(gallery: gallery, index: index)
        let job = DownloadJobID(gid: gallery.gid, pageIndex: index)

        if let content = try await fileStore.loadPage(gallery: gallery, index: index) {
            if checkpoints[gallery.gid] != nil {
                await reconcileCompletedPage(job, content: content)
            }
            return content
        }
        if let checkpoint = checkpoints[gallery.gid],
           checkpoint.storageCommitted == true,
           let profileID = checkpoint.storageProfileID,
           let smbStorage {
            let remoteDirectoryName: String
            if let storedName = checkpoint.directoryName {
                remoteDirectoryName = storedName
            } else {
                remoteDirectoryName = await fileStore.galleryDirectoryName(gallery.gid)
            }
            if let remote = try await smbStorage.page(
                galleryID: gallery.gid,
                directoryName: remoteDirectoryName,
                profileID: profileID,
                index: index
            ) {
                return remote
            }
        }
        guard checkpoints[gallery.gid] != nil || synchronizeIfMissing else { return nil }

        await ensureReaderCheckpoint(for: gallery)
        markMissingPagePending(job)
        readerClaims.insert(job)
        await preemptBackgroundTransfer(for: job)
        if let content = try await fileStore.loadPage(gallery: gallery, index: index) {
            await reconcileCompletedPage(job, content: content)
            readerClaims.remove(job)
            pump()
            return content
        }
        try await persistState()
        try? await persistRepository(gid: gallery.gid)
        publish()
        pump()
        return nil
    }

    public func storePageFromReader(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload,
        synchronizeIfMissing: Bool
    ) async throws -> ReaderPageContent? {
        try await restoreIfNeeded()
        try Self.validateReaderRequest(gallery: gallery, index: index)
        guard checkpoints[gallery.gid] != nil || synchronizeIfMissing else { return nil }
        await ensureReaderCheckpoint(for: gallery)

        let job = DownloadJobID(gid: gallery.gid, pageIndex: index)
        markMissingPagePending(job)
        readerClaims.insert(job)
        await preemptBackgroundTransfer(for: job)
        do {
            if let content = try await fileStore.loadPage(gallery: gallery, index: index) {
                await reconcileCompletedPage(job, content: content)
                readerClaims.remove(job)
                pump()
                return content
            }

            let adopted = try await fileStore.adopt(
                payload: payload,
                gallery: gallery,
                index: index
            )
            try? await readerPageStore?.removePage(gallery: gallery, index: index)
            updatePage(job) { page in
                page.phase = .completed
                page.receivedBytes = adopted.byteCount
                page.expectedBytes = adopted.byteCount
                page.fileExtension = adopted.fileExtension
                page.resumeData = nil
                page.lastFailure = nil
                page.nextRetryAt = nil
            }
            if var checkpoint = checkpoints[gallery.gid] {
                checkpoint.updatedAt = Date()
                checkpoint.lastFailure = nil
                if checkpoint.completedPageCount == checkpoint.pages.count {
                    updateCompletionPhase(&checkpoint)
                } else if checkpoint.readerSynchronized == true {
                    checkpoint.phase = .paused
                } else if checkpoint.phase != .paused {
                    checkpoint.phase = .queued
                }
                checkpoints[gallery.gid] = checkpoint
                try await fileStore.saveSpiderInfo(for: checkpoint)
            }
            readerClaims.remove(job)
            try await persistState()
            try? await persistRepository(gid: gallery.gid)
            publish()
            scheduleStorageCommitIfNeeded(gid: gallery.gid)
            pump()
            return adopted.content
        } catch {
            readerClaims.remove(job)
            pump()
            throw error
        }
    }

    public func readerPageLoadDidFail(gallery: Gallery, index: Int) async {
        readerClaims.remove(DownloadJobID(gid: gallery.gid, pageIndex: index))
        pump()
    }

    public func loadReadingProgress(gallery: Gallery) async -> SpiderInfo? {
        guard (try? await restoreIfNeeded()) != nil else { return nil }
        return await fileStore.loadSpiderInfo(for: gallery)
    }

    public func updateReadingProgress(_ progress: SpiderInfo, gallery: Gallery) async {
        guard (try? await restoreIfNeeded()) != nil,
              progress.gid == gallery.gid,
              progress.token == gallery.token,
              progress.pages > 0,
              var checkpoint = checkpoints[gallery.gid] else { return }
        checkpoint.gallery.pages = progress.pages
        checkpoint.pages = Self.resizedPages(checkpoint.pages, count: progress.pages)
        checkpoint.readerStartPage = min(max(0, progress.startPage), progress.pages - 1)
        if progress.previewPages >= 0 { checkpoint.previewPageCount = progress.previewPages }
        if progress.previewPerPage >= 0 { checkpoint.previewPerPage = progress.previewPerPage }
        for (index, token) in progress.pageTokens
            where checkpoint.pages.indices.contains(index)
                && !token.isEmpty
                && token != SpiderInfo.tokenFailed {
            checkpoint.pageTokens[index] = token
        }
        checkpoint.updatedAt = Date()
        checkpoints[gallery.gid] = checkpoint
        try? await fileStore.saveSpiderInfo(for: checkpoint)
        try? await persistState()
        publish()
    }

    public func readerSessionDidClose(gallery: Gallery) async {
        readerClaims = readerClaims.filter { $0.gid != gallery.gid }
        pump()
    }

    private func ensureReaderCheckpoint(for gallery: Gallery) async {
        let now = Date()
        if var checkpoint = checkpoints[gallery.gid] {
            checkpoint.gallery = gallery
            checkpoint.pages = Self.resizedPages(checkpoint.pages, count: gallery.pages)
            checkpoint.updatedAt = now
            checkpoints[gallery.gid] = checkpoint
            return
        }
        let profileID = await smbStorage?.selectedSMBProfileID()
        let directoryName = try? await fileStore.prepareGallery(gallery)
        checkpoints[gallery.gid] = GalleryDownloadCheckpoint(
            gallery: gallery,
            directoryName: directoryName,
            phase: .paused,
            priority: 0,
            prefersOriginalImage: configuration.downloadsOriginalImage,
            createdAt: now,
            updatedAt: now,
            pages: (0..<gallery.pages).map { DownloadPageCheckpoint(index: $0) },
            readerSynchronized: true,
            readerStartPage: 0,
            storageProfileID: profileID,
            storageCommitted: profileID == nil
        )
    }

    private func markMissingPagePending(_ job: DownloadJobID) {
        guard var checkpoint = checkpoints[job.gid],
              checkpoint.pages.indices.contains(job.pageIndex) else { return }
        if checkpoint.pages[job.pageIndex].phase == .completed {
            checkpoint.pages[job.pageIndex].phase = .pending
            checkpoint.pages[job.pageIndex].receivedBytes = 0
            checkpoint.pages[job.pageIndex].expectedBytes = nil
            checkpoint.pages[job.pageIndex].fileExtension = nil
        }
        if checkpoint.phase == .finished {
            checkpoint.phase = checkpoint.readerSynchronized == true ? .paused : .queued
        }
        checkpoint.updatedAt = Date()
        checkpoints[job.gid] = checkpoint
    }

    private func preemptBackgroundTransfer(for job: DownloadJobID) async {
        if let task = preparationTasks.removeValue(forKey: job) {
            task.cancel()
            updatePage(job) { page in
                if page.phase == .preparing { page.phase = .pending }
            }
        }
        let transfers = activeTransfers.filter { $0.value == job }
        for (taskIdentifier, _) in transfers {
            ignoredTaskIdentifiers.insert(taskIdentifier)
            let resumeData = await transport.pause(taskIdentifier: taskIdentifier)
            activeTransfers.removeValue(forKey: taskIdentifier)
            progressPersistence.removeValue(forKey: job)
            updatePage(job) { page in
                page.phase = .pending
                page.resumeData = resumeData ?? page.resumeData
                page.nextRetryAt = nil
            }
        }
    }

    private func reconcileCompletedPage(
        _ job: DownloadJobID,
        content: ReaderPageContent
    ) async {
        guard var checkpoint = checkpoints[job.gid],
              checkpoint.pages.indices.contains(job.pageIndex) else { return }
        var page = checkpoint.pages[job.pageIndex]
        page.phase = .completed
        page.receivedBytes = Int64(content.data.count)
        page.expectedBytes = Int64(content.data.count)
        page.fileExtension = content.fileExtension
        page.resumeData = nil
        page.lastFailure = nil
        page.nextRetryAt = nil
        checkpoint.pages[job.pageIndex] = page
        checkpoint.lastFailure = nil
        checkpoint.updatedAt = Date()
        if checkpoint.completedPageCount == checkpoint.pages.count {
            updateCompletionPhase(&checkpoint)
        } else if checkpoint.readerSynchronized == true {
            checkpoint.phase = .paused
        } else if checkpoint.phase != .paused {
            checkpoint.phase = .queued
        }
        checkpoints[job.gid] = checkpoint
        try? await fileStore.saveSpiderInfo(for: checkpoint)
        try? await persistState()
        try? await persistRepository(gid: job.gid)
        publish()
        scheduleStorageCommitIfNeeded(gid: job.gid)
    }

    private static func validateReaderRequest(gallery: Gallery, index: Int) throws {
        guard gallery.gid >= 0,
              let token = gallery.token, !token.isEmpty,
              gallery.pages > 0,
              (0..<gallery.pages).contains(index) else {
            throw AppError.file(.invalidFormat)
        }
    }

    private func makeMaintenanceReport() async throws -> DownloadMaintenanceReport {
        guard let maintenanceRepository else {
            throw AppError.unsupported(.backgroundExecution)
        }
        let downloads = try await maintenanceRepository.maintenanceDownloads()
        let bindings = try await maintenanceRepository.maintenanceDirectoryBindings()
        let entries = try await fileStore.inventory()
        let downloadsByID = Dictionary(uniqueKeysWithValues: downloads.map { ($0.gid, $0) })
        let bindingsByID = Dictionary(uniqueKeysWithValues: bindings.map { ($0.gid, $0) })
        var entriesByID: [Int64: GalleryDownloadDiskEntry] = [:]
        var issues: [DownloadMaintenanceIssue] = []

        for entry in entries {
            guard let gid = entry.gid else {
                issues.append(DownloadMaintenanceIssue(
                    kind: .invalidMetadata,
                    directoryName: entry.directoryName,
                    byteCount: entry.byteCount,
                    detail: "目录名称和元数据都无法识别，已保留文件供人工检查。"
                ))
                continue
            }
            if entriesByID[gid] == nil || entry.metadataState == .valid {
                entriesByID[gid] = entry
            }
            guard downloadsByID[gid] == nil else { continue }
            let isRecoverable = checkpoints[gid] != nil || entry.metadataState == .valid
            issues.append(DownloadMaintenanceIssue(
                kind: isRecoverable ? .missingDownloadItem : .redundantDirectory,
                gid: gid,
                directoryName: entry.directoryName,
                expectedPageCount: entry.spiderInfo?.pages,
                actualPageCount: entry.imageFileCount,
                byteCount: entry.byteCount,
                detail: isRecoverable
                    ? "磁盘数据仍可读取，但下载列表项已经遗失。"
                    : "该目录没有对应的下载列表项，也没有可用于恢复的元数据。"
            ))
        }

        for gid in checkpoints.keys.sorted()
            where downloadsByID[gid] == nil && entriesByID[gid] == nil {
            let checkpoint = checkpoints[gid]
            issues.append(DownloadMaintenanceIssue(
                kind: .missingDownloadItem,
                gid: gid,
                directoryName: checkpoint?.directoryName
                    ?? GalleryDownloadDirectoryNaming.directoryName(
                        gid: gid,
                        title: checkpoint?.gallery.title ?? checkpoint?.gallery.titleJpn
                    ),
                expectedPageCount: checkpoint?.pages.count,
                actualPageCount: checkpoint?.completedPageCount,
                detail: "下载队列仍有可恢复的检查点，但数据库列表项已经遗失。"
            ))
        }

        for binding in bindings where downloadsByID[binding.gid] == nil {
            issues.append(DownloadMaintenanceIssue(
                kind: .directoryBindingMismatch,
                gid: binding.gid,
                directoryName: binding.directoryName,
                detail: "目录绑定没有对应的下载列表项，可安全移除这条失效绑定。"
            ))
        }

        for download in downloads {
            let gid = download.gid
            let checkpoint = checkpoints[gid]
            let binding = bindingsByID[gid]
            let isSMB = binding?.storageType == DownloadDirectoryBinding.smbStorageType
            let entry = entriesByID[gid]

            if !isSMB {
                if let entry {
                    if binding?.directoryName != entry.directoryName
                        || binding?.storageType != DownloadDirectoryBinding.localStorageType {
                        issues.append(DownloadMaintenanceIssue(
                            kind: .directoryBindingMismatch,
                            gid: gid,
                            directoryName: entry.directoryName,
                            detail: "目录存在，但保存的本地目录绑定已经缺失或指向旧名称。"
                        ))
                    }
                    if entry.metadataState != .valid,
                       download.state == .finished || entry.imageFileCount > 0 {
                        issues.append(DownloadMaintenanceIssue(
                            kind: .invalidMetadata,
                            gid: gid,
                            directoryName: entry.directoryName,
                            byteCount: entry.byteCount,
                            detail: entry.metadataState == .corrupt
                                ? "阅读元数据已损坏；可从队列检查点重建时将自动修复。"
                                : "下载目录缺少阅读元数据。"
                        ))
                    }
                    if download.state == .finished {
                        let expected = max(download.pages, checkpoint?.pages.count ?? 0)
                        let expectedIndices = expected > 0 ? Set(0..<expected) : []
                        if expected <= 0 || entry.imageFileCount != expected
                            || entry.pageIndices != expectedIndices {
                            issues.append(DownloadMaintenanceIssue(
                                kind: .inconsistentPageCount,
                                gid: gid,
                                directoryName: entry.directoryName,
                                expectedPageCount: expected,
                                actualPageCount: entry.imageFileCount,
                                byteCount: entry.byteCount,
                                detail: "完成状态与实际图片页不一致；修复时会清空残缺页并重置为未完成。"
                            ))
                        }
                    }
                } else if checkpoint == nil || download.state == .finished {
                    issues.append(DownloadMaintenanceIssue(
                        kind: .missingDirectory,
                        gid: gid,
                        directoryName: binding?.directoryName
                            ?? checkpoint?.directoryName
                            ?? GalleryDownloadDirectoryNaming.directoryName(
                                gid: gid,
                                title: download.title ?? download.titleJpn
                            ),
                        expectedPageCount: max(download.pages, checkpoint?.pages.count ?? 0),
                        actualPageCount: 0,
                        detail: "下载列表项存在，但绑定的本地目录已经遗失。"
                    ))
                }
            }

            let transientStates: Set<DownloadState> = [.waiting, .downloading, .updating, .goToNew]
            if (transientStates.contains(download.state) || download.state == .invalid),
               checkpoint == nil {
                issues.append(DownloadMaintenanceIssue(
                    kind: .interruptedDownload,
                    gid: gid,
                    directoryName: binding?.directoryName,
                    detail: "任务停留在临时状态，但没有可以继续的队列检查点。"
                ))
            }
        }

        issues.sort {
            if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
            if $0.gid != $1.gid { return ($0.gid ?? -1) < ($1.gid ?? -1) }
            return ($0.directoryName ?? "") < ($1.directoryName ?? "")
        }
        return DownloadMaintenanceReport(
            downloadCount: downloads.count,
            directoryCount: entries.count,
            issues: issues
        )
    }

    private func pauseForMaintenance(gid: Int64) async {
        if var checkpoint = checkpoints[gid] {
            checkpoint.phase = .paused
            checkpoint.updatedAt = Date()
            checkpoints[gid] = checkpoint
        }
        let preparing = preparationTasks.keys.filter { $0.gid == gid }
        for job in preparing {
            preparationTasks.removeValue(forKey: job)?.cancel()
            updatePage(job) { page in
                if page.phase == .preparing { page.phase = .pending }
            }
        }
        let transfers = activeTransfers.filter { $0.value.gid == gid }
        for (taskIdentifier, job) in transfers {
            ignoredTaskIdentifiers.insert(taskIdentifier)
            await transport.cancel(taskIdentifier: taskIdentifier)
            activeTransfers.removeValue(forKey: taskIdentifier)
            progressPersistence.removeValue(forKey: job)
            updatePage(job) { page in
                if page.phase == .transferring { page.phase = .pending }
            }
        }
    }

    private func downloadInfo(from checkpoint: GalleryDownloadCheckpoint) -> DownloadInfo {
        var info = DownloadInfo(gallery: checkpoint.gallery)
        info.state = switch checkpoint.phase {
        case .queued: .waiting
        case .downloading: .downloading
        case .committing: .updating
        case .paused: .none
        case .finished: .finished
        case .failed: .failed
        }
        info.time = Int64((checkpoint.createdAt.timeIntervalSince1970 * 1_000).rounded())
        info.finished = checkpoint.completedPageCount
        info.downloaded = checkpoint.completedPageCount
        info.total = checkpoint.pages.count
        info.fileSize = checkpoint.receivedBytes
        return info
    }

    private var hasPendingWork: Bool {
        checkpoints.values.contains {
            $0.phase == .queued || $0.phase == .downloading || $0.phase == .committing
        }
    }

    private func restoreIfNeeded() async throws {
        if isRestored { return }
        if let restorationTask {
            try await restorationTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { throw AppError.cancelled }
            try await self.restore()
        }
        restorationTask = task
        do {
            try await task.value
            restorationTask = nil
        } catch {
            restorationTask = nil
            throw error
        }
    }

    private func restore() async throws {
        try await fileStore.recoverMaintenanceTransaction()
        var loaded = try await fileStore.load()
        let existingTasks = await transport.existingTasks()
        var existingJobs: [DownloadJobID: BackgroundTransferTask] = [:]
        var duplicateTaskIdentifiers: [Int] = []
        for task in existingTasks.sorted(by: { $0.taskIdentifier < $1.taskIdentifier }) {
            let job = DownloadJobID(gid: task.job.galleryID, pageIndex: task.job.pageIndex)
            if existingJobs[job] == nil {
                existingJobs[job] = task
            } else {
                duplicateTaskIdentifiers.append(task.taskIdentifier)
            }
        }
        for identifier in duplicateTaskIdentifiers {
            ignoredTaskIdentifiers.insert(identifier)
            await transport.cancel(taskIdentifier: identifier)
        }

        for recordIndex in loaded.indices {
            var record = loaded[recordIndex]
            record.pages = Self.resizedPages(record.pages, count: record.gallery.pages)
            let binding = try? await repository?.directoryBinding(gid: record.gallery.gid)
            if record.storageProfileID == nil,
               let binding,
               binding.storageType == DownloadDirectoryBinding.smbStorageType,
               let profileID = binding.storageProfileID {
                record.storageProfileID = profileID
                record.storageCommitted = record.phase == .finished
            }
            record.directoryName = try await fileStore.prepareGallery(
                record.gallery,
                preferredDirectoryName: record.directoryName ?? binding?.directoryName,
                migratesLegacyName: binding?.storageType
                    != DownloadDirectoryBinding.smbStorageType
            )
            let remoteCommitted = record.storageProfileID != nil
                && record.storageCommitted == true
            let completed = await fileStore.completedPageIndices(for: record.gallery)
            for pageIndex in record.pages.indices {
                if remoteCommitted,
                   record.phase == .finished || record.pages[pageIndex].phase == .completed {
                    record.pages[pageIndex].phase = .completed
                    record.pages[pageIndex].resumeData = nil
                    record.pages[pageIndex].nextRetryAt = nil
                } else if completed.contains(pageIndex) {
                    record.pages[pageIndex].phase = .completed
                    record.pages[pageIndex].resumeData = nil
                    record.pages[pageIndex].nextRetryAt = nil
                } else {
                    let job = DownloadJobID(gid: record.gallery.gid, pageIndex: pageIndex)
                    if let task = existingJobs[job] {
                        record.pages[pageIndex].phase = .transferring
                        activeTransfers[task.taskIdentifier] = job
                    } else if record.pages[pageIndex].phase == .preparing
                                || record.pages[pageIndex].phase == .transferring {
                        record.pages[pageIndex].phase = .pending
                    } else if record.pages[pageIndex].phase == .completed {
                        record.pages[pageIndex].phase = .pending
                    }
                }
            }
            if record.completedPageCount == record.pages.count, !record.pages.isEmpty {
                updateCompletionPhase(&record)
            } else if record.phase == .downloading {
                record.phase = activeTransfers.values.contains(where: { $0.gid == record.gallery.gid })
                    ? .downloading : .queued
            } else if record.phase == .committing {
                record.phase = .queued
            } else if record.phase == .finished {
                record.phase = record.readerSynchronized == true ? .paused : .queued
            }
            loaded[recordIndex] = record
        }
        checkpoints = loaded.reduce(into: [:]) { result, checkpoint in
            let gid = checkpoint.gallery.gid
            if result[gid].map({ $0.updatedAt < checkpoint.updatedAt }) ?? true {
                result[gid] = checkpoint
            }
        }

        for task in existingTasks where checkpoints[task.job.galleryID] == nil {
            ignoredTaskIdentifiers.insert(task.taskIdentifier)
            await transport.cancel(taskIdentifier: task.taskIdentifier)
        }
        isRestored = true
        startEventConsumption()
        try await persistState()
        publish()
        pump()
    }

    private func startEventConsumption() {
        guard eventTask == nil else { return }
        let transport = self.transport
        eventTask = Task { [weak self] in
            let stream = await transport.events()
            for await event in stream {
                guard !Task.isCancelled else { break }
                await self?.handle(event)
            }
        }
    }

    private func pump() {
        guard isRestored, !isSchedulingSuspended else { return }
        for checkpoint in checkpoints.values where checkpoint.phase == .committing {
            scheduleStorageCommitIfNeeded(gid: checkpoint.gallery.gid)
        }
        guard pageNetwork != nil else { return }
        while activeTransfers.count + preparationTasks.count < configuration.maxConcurrentTasks,
              let job = nextJob() {
            updatePage(job) { page in
                page.phase = .preparing
                page.attempts += 1
                page.lastFailure = nil
                page.nextRetryAt = nil
            }
            if var checkpoint = checkpoints[job.gid] {
                checkpoint.phase = .downloading
                checkpoint.updatedAt = Date()
                checkpoints[job.gid] = checkpoint
            }
            let task = Task { [weak self] in
                guard let self else { return }
                await self.prepareTransfer(job)
            }
            preparationTasks[job] = task
        }
        scheduleRetryWakeupIfNeeded()
        publish()
    }

    private func nextJob() -> DownloadJobID? {
        let now = Date()
        let ordered = checkpoints.values
            .filter { $0.phase == .queued || $0.phase == .downloading }
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.gallery.gid < $1.gallery.gid
            }
        for checkpoint in ordered {
            let indices = configuration.ordersPagesAscending
                ? Array(checkpoint.pages.indices)
                : Array(checkpoint.pages.indices.reversed())
            for index in indices {
                let page = checkpoint.pages[index]
                let job = DownloadJobID(gid: checkpoint.gallery.gid, pageIndex: index)
                guard page.phase == .pending,
                      page.nextRetryAt.map({ $0 <= now }) ?? true,
                      preparationTasks[job] == nil,
                      !readerClaims.contains(job),
                      !activeTransfers.values.contains(job) else { continue }
                return job
            }
        }
        return nil
    }

    private func prepareTransfer(_ job: DownloadJobID) async {
        do {
            if try await adoptCachedPageIfAvailable(job) { return }
            guard let network = pageNetwork else { throw AppError.unsupported(.backgroundExecution) }
            let pageToken = try await token(for: job, network: network)
            let previousToken = job.pageIndex > 0
                ? try? await token(
                    for: DownloadJobID(gid: job.gid, pageIndex: job.pageIndex - 1),
                    network: network
                )
                : nil
            try Task.checkCancellation()
            guard let checkpoint = checkpoints[job.gid],
                  checkpoint.phase != .paused,
                  checkpoint.pages.indices.contains(job.pageIndex),
                  checkpoint.pages[job.pageIndex].phase == .preparing else {
                throw CancellationError()
            }

            let resolved: ReaderResolvedPage
            do {
                resolved = try await network.resolvePage(
                    gallery: checkpoint.gallery,
                    index: job.pageIndex,
                    pageToken: pageToken,
                    previousPageToken: previousToken,
                    showKey: checkpoint.showKey,
                    forceHTML: false,
                    prefersOriginal: checkpoint.prefersOriginalImage
                )
            } catch ReaderPageNetworkError.keyMismatch {
                if var current = checkpoints[job.gid] {
                    current.showKey = nil
                    checkpoints[job.gid] = current
                }
                resolved = try await network.resolvePage(
                    gallery: checkpoint.gallery,
                    index: job.pageIndex,
                    pageToken: pageToken,
                    previousPageToken: previousToken,
                    showKey: nil,
                    forceHTML: true,
                    prefersOriginal: checkpoint.prefersOriginalImage
                )
            }
            try Task.checkCancellation()
            guard let sourceURL = URL(string: resolved.imageURL),
                  let refererURL = URL(string: resolved.refererURL) else {
                throw ReaderPageNetworkError.invalidImageURL
            }
            guard var current = checkpoints[job.gid],
                  current.phase != .paused,
                  current.pages[job.pageIndex].phase == .preparing else {
                throw CancellationError()
            }
            if let showKey = resolved.showKey { current.showKey = showKey }
            let attempt = current.pages[job.pageIndex].attempts
            let resumeData = current.pages[job.pageIndex].resumeData
            checkpoints[job.gid] = current

            var request = URLRequest(url: sourceURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = TimeInterval(configuration.timeoutSeconds ?? 30)
            request.setValue(refererURL.absoluteString, forHTTPHeaderField: "Referer")
            for (name, value) in requestHeaders(sourceURL) {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let transferJob = BackgroundTransferJob(
                galleryID: job.gid,
                directoryName: current.directoryName,
                pageIndex: job.pageIndex,
                attempt: attempt,
                sourceURL: sourceURL,
                permitsRedirect: resolved.permitsRedirect
            )
            let taskIdentifier = await transport.start(
                request: request,
                job: transferJob,
                resumeData: resumeData
            )
            if Task.isCancelled || checkpoints[job.gid]?.phase == .paused {
                let producedResumeData = await transport.pause(taskIdentifier: taskIdentifier)
                preparationTasks.removeValue(forKey: job)
                updatePage(job) { page in
                    page.phase = .pending
                    page.resumeData = producedResumeData ?? resumeData
                    page.nextRetryAt = nil
                }
                try? await persistState()
                publish()
                pump()
                return
            }
            preparationTasks.removeValue(forKey: job)
            activeTransfers[taskIdentifier] = job
            updatePage(job) { page in
                page.phase = .transferring
                page.resumeData = nil
            }
            try await persistState()
            publish()
            pump()
        } catch {
            preparationTasks.removeValue(forKey: job)
            if checkpoints[job.gid]?.phase == .paused
                || error is CancellationError
                || (error as? AppError) == .cancelled {
                updatePage(job) { $0.phase = .pending }
                try? await persistState()
                publish()
                pump()
                return
            }
            await handleFailure(job: job, error: error, resumeData: nil)
        }
    }

    private func adoptCachedPageIfAvailable(_ job: DownloadJobID) async throws -> Bool {
        guard let checkpoint = checkpoints[job.gid],
              checkpoint.phase != .paused,
              checkpoint.pages.indices.contains(job.pageIndex),
              checkpoint.pages[job.pageIndex].phase == .preparing else { return false }

        if let content = try await fileStore.loadPage(
            gallery: checkpoint.gallery,
            index: job.pageIndex
        ) {
            preparationTasks.removeValue(forKey: job)
            await reconcileCompletedPage(job, content: content)
            pump()
            return true
        }
        guard let readerPageStore,
              let cached = try? await readerPageStore.loadPage(
                gallery: checkpoint.gallery,
                index: job.pageIndex
              ) else { return false }
        try Task.checkCancellation()
        guard let current = checkpoints[job.gid],
              current.pages.indices.contains(job.pageIndex),
              current.pages[job.pageIndex].phase == .preparing,
              !readerClaims.contains(job) else { throw CancellationError() }

        let adopted = try await fileStore.adopt(
            payload: ReaderPagePayload(
                data: cached.data,
                contentType: cached.contentType,
                fileExtension: cached.fileExtension
            ),
            gallery: checkpoint.gallery,
            index: job.pageIndex
        )
        try? await readerPageStore.removePage(
            gallery: checkpoint.gallery,
            index: job.pageIndex
        )
        preparationTasks.removeValue(forKey: job)
        updatePage(job) { page in
            page.phase = .completed
            page.receivedBytes = adopted.byteCount
            page.expectedBytes = adopted.byteCount
            page.fileExtension = adopted.fileExtension
            page.resumeData = nil
            page.lastFailure = nil
            page.nextRetryAt = nil
        }
        if var current = checkpoints[job.gid] {
            current.updatedAt = Date()
            current.lastFailure = nil
            if current.completedPageCount == current.pages.count {
                updateCompletionPhase(&current)
            } else {
                current.phase = .queued
            }
            checkpoints[job.gid] = current
            try await fileStore.saveSpiderInfo(for: current)
        }
        try await persistState()
        try? await persistRepository(gid: job.gid)
        publish()
        scheduleStorageCommitIfNeeded(gid: job.gid)
        pump()
        return true
    }

    private func token(
        for job: DownloadJobID,
        network: any ReaderPageNetwork
    ) async throws -> String {
        if let token = checkpoints[job.gid]?.pageTokens[job.pageIndex], !token.isEmpty {
            return token
        }
        for _ in 0..<2 {
            guard let checkpoint = checkpoints[job.gid] else { throw AppError.file(.notFound) }
            let previewPage = checkpoint.previewPerPage > 0
                ? job.pageIndex / checkpoint.previewPerPage
                : 0
            let page = try await network.fetchTokenPage(
                gallery: checkpoint.gallery,
                previewPage: previewPage
            )
            try Task.checkCancellation()
            guard page.pageCount > 0, !page.pageTokens.isEmpty else {
                throw AppError.remoteProtocolChanged
            }
            guard var current = checkpoints[job.gid], current.phase != .paused else {
                throw CancellationError()
            }
            current.gallery.pages = page.pageCount
            current.pages = Self.resizedPages(current.pages, count: page.pageCount)
            current.previewPageCount = max(1, page.previewPageCount)
            current.previewPerPage = max(1, page.previewPerPage)
            for (index, value) in page.pageTokens
                where current.pages.indices.contains(index) && !value.isEmpty {
                current.pageTokens[index] = value
            }
            current.updatedAt = Date()
            checkpoints[job.gid] = current
            try? await fileStore.saveSpiderInfo(for: current)
            try await persistState()
            if let token = current.pageTokens[job.pageIndex], !token.isEmpty { return token }
        }
        throw AppError.remoteProtocolChanged
    }

    private func handle(_ event: BackgroundTransferEvent) async {
        switch event {
        case let .progress(taskIdentifier, job, receivedBytes, expectedBytes):
            guard !ignoredTaskIdentifiers.contains(taskIdentifier) else { return }
            guard let id = activeTransfers[taskIdentifier],
                  id.gid == job.galleryID, id.pageIndex == job.pageIndex else { return }
            updatePage(id) { page in
                page.receivedBytes = max(page.receivedBytes, receivedBytes)
                if let expectedBytes, expectedBytes > 0 { page.expectedBytes = expectedBytes }
            }
            publish()
            let now = Date()
            let previous = progressPersistence[id]
            if previous == nil
                || receivedBytes - (previous?.bytes ?? 0) >= 1_048_576
                || now.timeIntervalSince(previous?.date ?? .distantPast) >= 5 {
                progressPersistence[id] = (receivedBytes, now)
                try? await persistState()
            }

        case let .completed(taskIdentifier, job, stagedFileURL, response):
            if ignoredTaskIdentifiers.remove(taskIdentifier) != nil {
                await fileStore.discardStagedFile(stagedFileURL)
                return
            }
            let id = activeTransfers.removeValue(forKey: taskIdentifier)
                ?? DownloadJobID(gid: job.galleryID, pageIndex: job.pageIndex)
            progressPersistence.removeValue(forKey: id)
            guard checkpoints[id.gid] != nil else {
                await fileStore.discardStagedFile(stagedFileURL)
                return
            }
            do {
                let finalized = try await fileStore.finalize(
                    stagedURL: stagedFileURL,
                    job: job,
                    response: response
                )
                updatePage(id) { page in
                    page.phase = .completed
                    page.receivedBytes = finalized.byteCount
                    page.expectedBytes = finalized.expectedByteCount ?? finalized.byteCount
                    page.fileExtension = finalized.fileExtension
                    page.resumeData = nil
                    page.lastFailure = nil
                    page.nextRetryAt = nil
                }
                if var checkpoint = checkpoints[id.gid] {
                    checkpoint.updatedAt = Date()
                    checkpoint.lastFailure = nil
                    if checkpoint.completedPageCount == checkpoint.pages.count {
                        updateCompletionPhase(&checkpoint)
                    } else if checkpoint.phase != .paused {
                        checkpoint.phase = .queued
                    }
                    checkpoints[id.gid] = checkpoint
                    try? await fileStore.saveSpiderInfo(for: checkpoint)
                }
                try await persistState()
                try? await persistRepository(gid: id.gid)
                publish()
                scheduleStorageCommitIfNeeded(gid: id.gid)
                pump()
            } catch {
                await handleFailure(job: id, error: error, resumeData: nil)
            }

        case let .failed(taskIdentifier, job, resumeData, errorCode):
            if ignoredTaskIdentifiers.remove(taskIdentifier) != nil { return }
            let id = activeTransfers.removeValue(forKey: taskIdentifier)
                ?? DownloadJobID(gid: job.galleryID, pageIndex: job.pageIndex)
            progressPersistence.removeValue(forKey: id)
            guard let checkpoint = checkpoints[id.gid] else { return }
            if checkpoint.phase == .paused {
                updatePage(id) { page in
                    page.phase = .pending
                    page.resumeData = resumeData
                }
                try? await persistState()
                publish()
                pump()
            } else {
                await handleFailure(
                    job: id,
                    error: Self.appError(forURLSessionCode: errorCode),
                    resumeData: resumeData
                )
            }
        }
    }

    private func handleFailure(job: DownloadJobID, error: any Error, resumeData: Data?) async {
        guard var checkpoint = checkpoints[job.gid],
              checkpoint.pages.indices.contains(job.pageIndex) else { return }
        let failure = GalleryDownloadFailure(error)
        var page = checkpoint.pages[job.pageIndex]
        page.resumeData = resumeData
        page.lastFailure = failure
        if failure.isRetryable, page.attempts < maximumPageAttempts {
            page.phase = .pending
            let delay = min(60.0, pow(2, Double(max(0, page.attempts - 1))))
            page.nextRetryAt = Date().addingTimeInterval(delay)
            checkpoint.phase = .queued
        } else {
            page.phase = .failed
            page.nextRetryAt = nil
            checkpoint.phase = .failed
        }
        checkpoint.pages[job.pageIndex] = page
        checkpoint.lastFailure = failure
        checkpoint.updatedAt = Date()
        checkpoints[job.gid] = checkpoint

        if checkpoint.phase == .failed {
            let galleryTransfers = activeTransfers.filter { $0.value.gid == job.gid }
            for (identifier, activeJob) in galleryTransfers {
                ignoredTaskIdentifiers.insert(identifier)
                await transport.cancel(taskIdentifier: identifier)
                activeTransfers.removeValue(forKey: identifier)
                updatePage(activeJob) { activePage in
                    if activePage.phase == .transferring { activePage.phase = .pending }
                }
            }
            let galleryPreparations = preparationTasks.keys.filter { $0.gid == job.gid }
            for activeJob in galleryPreparations {
                preparationTasks.removeValue(forKey: activeJob)?.cancel()
                updatePage(activeJob) { activePage in
                    if activePage.phase == .preparing { activePage.phase = .pending }
                }
            }
        }
        try? await persistState()
        try? await persistRepository(gid: job.gid)
        publish()
        if failure.isRetryable { scheduleBackgroundWork() }
        pump()
    }

    private func updatePage(
        _ job: DownloadJobID,
        mutation: (inout DownloadPageCheckpoint) -> Void
    ) {
        guard var checkpoint = checkpoints[job.gid],
              checkpoint.pages.indices.contains(job.pageIndex) else { return }
        mutation(&checkpoint.pages[job.pageIndex])
        checkpoint.updatedAt = Date()
        checkpoints[job.gid] = checkpoint
    }

    private func updateCompletionPhase(_ checkpoint: inout GalleryDownloadCheckpoint) {
        guard checkpoint.completedPageCount == checkpoint.pages.count,
              !checkpoint.pages.isEmpty else { return }
        if checkpoint.storageProfileID != nil,
           checkpoint.storageCommitted != true,
           smbStorage != nil {
            checkpoint.phase = .committing
        } else {
            if checkpoint.storageProfileID == nil { checkpoint.storageCommitted = true }
            checkpoint.phase = .finished
        }
    }

    private func scheduleStorageCommitIfNeeded(gid: Int64) {
        guard storageCommitTasks[gid] == nil,
              let checkpoint = checkpoints[gid],
              checkpoint.phase == .committing,
              checkpoint.storageCommitted != true,
              let profileID = checkpoint.storageProfileID,
              let smbStorage else { return }
        let fileStore = self.fileStore
        let directoryName = checkpoint.directoryName
            ?? GalleryDownloadDirectoryNaming.directoryName(for: checkpoint.gallery)
        storageCommitTasks[gid] = Task { [weak self] in
            do {
                let originals = try await fileStore.originalsDirectoryURL(gid: gid)
                try Task.checkCancellation()
                try await smbStorage.commitDownload(SMBDownloadCommitRequest(
                    galleryID: gid,
                    directoryName: directoryName,
                    profileID: profileID,
                    localOriginalsDirectory: originals
                ))
                await self?.storageCommitFinished(gid: gid, failure: nil)
            } catch {
                await self?.storageCommitFinished(
                    gid: gid,
                    failure: GalleryDownloadFailure(error)
                )
            }
        }
    }

    private func storageCommitFinished(gid: Int64, failure: GalleryDownloadFailure?) async {
        storageCommitTasks.removeValue(forKey: gid)
        guard var checkpoint = checkpoints[gid] else { return }
        if let failure {
            if failure == .cancelled {
                if checkpoint.phase == .committing { checkpoint.phase = .queued }
            } else {
                checkpoint.phase = .failed
                checkpoint.lastFailure = failure
            }
        } else {
            checkpoint.storageCommitted = true
            checkpoint.phase = .finished
            checkpoint.lastFailure = nil
        }
        checkpoint.updatedAt = Date()
        checkpoints[gid] = checkpoint
        try? await persistState()
        try? await persistRepository(gid: gid)
        if failure == nil {
            // Originals are now remote; thumbnails and metadata deliberately remain local.
            try? await fileStore.removePageFiles(gid: gid)
        } else if checkpoint.phase == .queued {
            scheduleBackgroundWork()
        }
        publish()
        pump()
    }

    private func persistState() async throws {
        let ordered = checkpoints.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.gallery.gid < $1.gallery.gid
        }
        try await fileStore.save(ordered)
    }

    private func cancelActiveWorkForIntegrityRepair(gid: Int64) async {
        if var checkpoint = checkpoints[gid] {
            checkpoint.phase = .paused
            checkpoint.updatedAt = Date()
            checkpoints[gid] = checkpoint
        }
        if let commitTask = storageCommitTasks.removeValue(forKey: gid) {
            commitTask.cancel()
            await commitTask.value
        }
        let preparing = preparationTasks.keys.filter { $0.gid == gid }
        var cancelledPreparations: [Task<Void, Never>] = []
        for job in preparing {
            if let task = preparationTasks.removeValue(forKey: job) {
                task.cancel()
                cancelledPreparations.append(task)
            }
        }
        // A cancelled preparation calls back into this actor before it exits. Let those stale
        // callbacks drain before installing a fresh checkpoint, otherwise they could remove or
        // reset a newly scheduled task with the same gid/page key.
        for task in cancelledPreparations {
            await task.value
        }
        let transfers = activeTransfers.filter { $0.value.gid == gid }
        for (taskIdentifier, job) in transfers {
            ignoredTaskIdentifiers.insert(taskIdentifier)
            await transport.cancel(taskIdentifier: taskIdentifier)
            activeTransfers.removeValue(forKey: taskIdentifier)
            progressPersistence.removeValue(forKey: job)
        }
    }

    private func persistRepository(gid: Int64) async throws {
        guard let repository, let checkpoint = checkpoints[gid] else { return }
        var info = DownloadInfo(gallery: checkpoint.gallery)
        if let existing = try? await repository.download(gid: gid) {
            info.label = existing.label
            info.archiveUri = existing.archiveUri
        }
        info.state = switch checkpoint.phase {
        case .queued: .waiting
        case .downloading: .downloading
        case .committing: .updating
        case .paused: .none
        case .finished: .finished
        case .failed: .failed
        }
        info.time = Int64((checkpoint.createdAt.timeIntervalSince1970 * 1_000).rounded())
        info.finished = checkpoint.completedPageCount
        info.downloaded = checkpoint.completedPageCount
        info.total = checkpoint.pages.count
        info.fileSize = checkpoint.receivedBytes
        try await repository.upsertDownload(info)
        let directoryName: String
        if let storedName = checkpoint.directoryName {
            directoryName = storedName
        } else {
            directoryName = await fileStore.galleryDirectoryName(gid)
        }
        let storageType = checkpoint.storageProfileID == nil
            ? DownloadDirectoryBinding.localStorageType
            : DownloadDirectoryBinding.smbStorageType
        try await repository.upsertDirectoryBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: directoryName,
            storageType: storageType,
            storageProfileID: checkpoint.storageProfileID
        ))
        try await fileStore.saveStorageBindingManifest(
            directoryName: directoryName,
            storageType: storageType,
            profileID: checkpoint.storageProfileID
        )
    }

    private func snapshotValues() -> [GalleryDownloadSnapshot] {
        checkpoints.values.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.gallery.gid > $1.gallery.gid
        }.map(\.snapshot)
    }

    private func publish() {
        let values = snapshotValues()
        for observer in observers.values { observer.yield(values) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private func scheduleRetryWakeupIfNeeded() {
        retryWakeupTask?.cancel()
        let earliest = checkpoints.values
            .flatMap(\.pages)
            .compactMap(\.nextRetryAt)
            .min()
        guard let earliest else {
            retryWakeupTask = nil
            return
        }
        let delay = max(0, earliest.timeIntervalSinceNow)
        retryWakeupTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            await self.retryWakeupFired()
        }
    }

    private func retryWakeupFired() {
        retryWakeupTask = nil
        pump()
    }

    private static func resizedPages(
        _ existing: [DownloadPageCheckpoint],
        count: Int
    ) -> [DownloadPageCheckpoint] {
        guard count > 0 else { return [] }
        if existing.count == count { return existing }
        if existing.count > count { return Array(existing.prefix(count)) }
        return existing + (existing.count..<count).map { DownloadPageCheckpoint(index: $0) }
    }

    private static func appError(forURLSessionCode code: Int) -> AppError {
        switch code {
        case NSURLErrorCancelled: .cancelled
        case NSURLErrorNotConnectedToInternet: .network(.offline)
        case NSURLErrorTimedOut: .network(.timeout)
        case NSURLErrorNetworkConnectionLost: .network(.connectionLost)
        case NSFileWriteOutOfSpaceError: .storageFull
        case NSFileWriteUnknownError: .file(.notWritable)
        default: .network(.badResponse)
        }
    }

    private nonisolated static func defaultRootURL() -> URL {
        let fileManager = FileManager.default
        let base = (try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent("EhViewer", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
    }
}
