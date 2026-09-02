import XCTest
import Database
import Domain
import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DownloadCore

final class DownloadCoreTests: XCTestCase {
    func testCoordinatorAcceptsDownloadIntent() async throws {
        let coordinator = DownloadCoordinator()
        try await coordinator.submit(DownloadIntent(resourceID: "skeleton-resource"))
        XCTAssertEqual(DownloadCoreModule.name, "DownloadCore")
    }

    func testRemoteFileNamesAreSanitizedAndKeepAUsefulExtension() {
        XCTAssertEqual(
            RemoteFileDownloadService.sanitizedFileName("../bad/name", fallbackExtension: "torrent"),
            "_bad_name.torrent"
        )
        XCTAssertEqual(
            RemoteFileDownloadService.sanitizedFileName("gallery.zip", fallbackExtension: "zip"),
            "gallery.zip"
        )
    }

    func testRemoteFileDownloadStreamsIntoFilesVisibleDestination() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RemoteDownloadURLProtocol.self]
        let service = RemoteFileDownloadService(
            sessionConfiguration: configuration,
            destinationDirectory: directory
        )

        let result = try await service.download(RemoteFileDownloadRequest(
            sourceURL: URL(string: "https://example.test/file")!,
            suggestedFileName: "sample.torrent"
        ))

        XCTAssertEqual(result.fileURL.lastPathComponent, "sample.torrent")
        XCTAssertEqual(try Data(contentsOf: result.fileURL), Data("torrent bytes".utf8))
        XCTAssertEqual(result.byteCount, 13)
    }

    func testGalleryQueueHonorsConcurrencyAndOriginalPreferenceAndWritesPages() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = DownloadNetworkStub(pageCount: 3)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: network,
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(
            maxConcurrentTasks: 2,
            downloadsOriginalImage: true
        ))

        try await coordinator.enqueue(gallery: gallery(gid: 101, pages: 3))
        try await eventually { await transport.startedCount == 2 }
        let initialPeak = await transport.peakActiveCount
        XCTAssertEqual(initialPeak, 2)

        for identifier in await transport.activeTaskIdentifiers() {
            try await transport.complete(taskIdentifier: identifier)
        }
        try await eventually { await transport.startedCount == 3 }
        for identifier in await transport.activeTaskIdentifiers() {
            try await transport.complete(taskIdentifier: identifier)
        }
        try await eventually {
            await coordinator.snapshots().first?.phase == .finished
        }

        let finishedSnapshots = await coordinator.snapshots()
        let snapshot = try XCTUnwrap(finishedSnapshots.first)
        XCTAssertEqual(snapshot.completedPages, 3)
        XCTAssertEqual(snapshot.totalPages, 3)
        XCTAssertTrue(snapshot.prefersOriginalImage)
        let originalPreferences = await network.originalPreferences()
        let finalPeak = await transport.peakActiveCount
        XCTAssertEqual(originalPreferences, [true, true, true])
        XCTAssertEqual(finalPeak, 2)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("101-Gallery 101/00000001.jpg").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("101-Gallery 101/00000003.jpg").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("101-Gallery 101/metadata/gallery.ehviewer").path
        ))
    }

    func testCompletedDownloadCommitsToSMBAndReaderFallsBackToRemotePage() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = DownloadNetworkStub(pageCount: 1)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let smbStorage = DownloadSMBStorageStub(profileID: "home-nas")
        let coordinator = DownloadCoordinator(
            pageNetwork: network,
            smbStorage: smbStorage,
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))

        let remoteGallery = gallery(gid: 111, pages: 1)
        try await coordinator.enqueue(gallery: remoteGallery)
        try await eventually { await transport.startedCount == 1 }
        let activeTaskIdentifiers = await transport.activeTaskIdentifiers()
        let taskIdentifier = try XCTUnwrap(activeTaskIdentifiers.first)
        try await transport.complete(taskIdentifier: taskIdentifier)
        try await eventually(timeout: 3) {
            await coordinator.snapshots().first?.phase == .finished
        }

        let commitRequests = await smbStorage.commitRequests()
        XCTAssertEqual(commitRequests.map(\.profileID), ["home-nas"])
        XCTAssertEqual(commitRequests.map(\.directoryName), ["111-Gallery 111"])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("111-Gallery 111/00000001.jpg").path
        ))

        let remotePage = try await coordinator.pageForReading(
            gallery: remoteGallery,
            index: 0,
            synchronizeIfMissing: false
        )
        let storedPage = await smbStorage.storedPage(galleryID: 111, index: 0)
        XCTAssertEqual(remotePage?.origin, .smb)
        XCTAssertEqual(remotePage?.data, storedPage)
    }

    func testPausedQueueAndResumeDataSurviveCoordinatorRestart() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstNetwork = DownloadNetworkStub(pageCount: 1)
        let firstTransport = BackgroundTransportStub(
            stagingRoot: root.appendingPathComponent("Staging")
        )
        let firstCoordinator = DownloadCoordinator(
            pageNetwork: firstNetwork,
            rootURL: root,
            transport: firstTransport
        )
        await firstCoordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))
        try await firstCoordinator.enqueue(gallery: gallery(gid: 202, pages: 1))
        try await eventually { await firstTransport.startedCount == 1 }

        await firstCoordinator.pause(gid: 202)
        let pausedSnapshots = await firstCoordinator.snapshots()
        let paused = try XCTUnwrap(pausedSnapshots.first)
        let firstActiveCount = await firstTransport.activeCount
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertEqual(firstActiveCount, 0)

        let restoredNetwork = DownloadNetworkStub(pageCount: 1)
        let restoredTransport = BackgroundTransportStub(
            stagingRoot: root.appendingPathComponent("Staging")
        )
        let restoredCoordinator = DownloadCoordinator(
            pageNetwork: restoredNetwork,
            rootURL: root,
            transport: restoredTransport
        )
        let restoredSnapshots = await restoredCoordinator.snapshots()
        let restored = try XCTUnwrap(restoredSnapshots.first)
        XCTAssertEqual(restored.phase, .paused)
        XCTAssertFalse(restored.prefersOriginalImage)

        try await restoredCoordinator.resume(gid: 202)
        try await eventually { await restoredTransport.startedCount == 1 }
        let lastRestoredStart = await restoredTransport.lastStart()
        let resumedStart = try XCTUnwrap(lastRestoredStart)
        XCTAssertEqual(resumedStart.resumeData, BackgroundTransportStub.resumeData)
        try await restoredTransport.complete(taskIdentifier: resumedStart.taskIdentifier)
        try await eventually {
            await restoredCoordinator.snapshots().first?.phase == .finished
        }
    }

    func testDeletingDownloadCancelsWorkAndRemovesGalleryFiles() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = DownloadNetworkStub(pageCount: 1)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: network,
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))
        try await coordinator.enqueue(gallery: gallery(gid: 505, pages: 1))
        try await eventually { await transport.startedCount == 1 }
        let taskIdentifiers = await transport.activeTaskIdentifiers()
        let task = try XCTUnwrap(taskIdentifiers.first)

        try await transport.complete(taskIdentifier: task)
        try await eventually { await coordinator.snapshots().first?.phase == .finished }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("505-Gallery 505/00000001.jpg").path
        ))

        try await coordinator.delete(gid: 505)

        let remainingSnapshots = await coordinator.snapshots()
        XCTAssertTrue(remainingSnapshots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("505-Gallery 505").path
        ))
        let activeCount = await transport.activeCount
        XCTAssertEqual(activeCount, 0)
    }

    func testTransientFailureRetriesWithResumeData() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = DownloadNetworkStub(pageCount: 1)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: network,
            rootURL: root,
            transport: transport,
            maximumPageAttempts: 3
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))
        try await coordinator.enqueue(gallery: gallery(gid: 303, pages: 1))
        try await eventually { await transport.startedCount == 1 }
        let initialStart = await transport.lastStart()
        let first = try XCTUnwrap(initialStart)
        let retryData = Data("retry-checkpoint".utf8)

        await transport.fail(
            taskIdentifier: first.taskIdentifier,
            errorCode: NSURLErrorNetworkConnectionLost,
            resumeData: retryData
        )
        try await eventually(timeout: 3) { await transport.startedCount == 2 }
        let retryStart = await transport.lastStart()
        let retried = try XCTUnwrap(retryStart)
        XCTAssertEqual(retried.resumeData, retryData)
        XCTAssertEqual(retried.job.attempt, 2)
        try await transport.complete(taskIdentifier: retried.taskIdentifier)
        try await eventually {
            await coordinator.snapshots().first?.phase == .finished
        }
        let finalSnapshots = await coordinator.snapshots()
        XCTAssertEqual(finalSnapshots.first?.retryCount, 1)
    }

    func testSiblingCancellationDoesNotReplaceFatalDownloadError() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = DownloadNetworkStub(pageCount: 2)
        let transport = BackgroundTransportStub(
            stagingRoot: root.appendingPathComponent("Staging"),
            emitsCancellationOnCancel: true
        )
        let coordinator = DownloadCoordinator(
            pageNetwork: network,
            rootURL: root,
            transport: transport,
            maximumPageAttempts: 1
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 2))
        try await coordinator.enqueue(gallery: gallery(gid: 404, pages: 2))
        try await eventually { await transport.startedCount == 2 }
        let activeIdentifiers = await transport.activeTaskIdentifiers()
        let identifier = try XCTUnwrap(activeIdentifiers.first)

        await transport.fail(
            taskIdentifier: identifier,
            errorCode: NSURLErrorBadServerResponse,
            resumeData: nil
        )
        try await eventually {
            await coordinator.snapshots().first?.phase == .failed
        }
        try await Task.sleep(for: .milliseconds(50))
        let failedSnapshots = await coordinator.snapshots()
        XCTAssertEqual(failedSnapshots.first?.lastError, .network(.badResponse))
    }

    func testReaderSynchronizationPersistsPartialPagesAndReadingProgressAcrossRestart() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gallery = gallery(gid: 606, pages: 3)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: DownloadNetworkStub(pageCount: 3),
            rootURL: root,
            transport: transport
        )

        let initial = try await coordinator.pageForReading(
            gallery: gallery,
            index: 1,
            synchronizeIfMissing: true
        )
        XCTAssertNil(initial)
        let adopted = try await coordinator.storePageFromReader(
            gallery: gallery,
            index: 1,
            payload: ReaderPagePayload(
                data: jpegData(0x61),
                contentType: "image/jpeg",
                fileExtension: "jpg"
            ),
            synchronizeIfMissing: true
        )
        XCTAssertEqual(adopted?.origin, .downloadDirectory)

        var progress = SpiderInfo(gid: gallery.gid, token: gallery.token)
        progress.pages = 3
        progress.previewPages = 1
        progress.previewPerPage = 3
        progress.startPage = 2
        progress.pageTokens = [1: "reader-token-1"]
        await coordinator.updateReadingProgress(progress, gallery: gallery)

        let partialSnapshots = await coordinator.snapshots()
        let partial = try XCTUnwrap(partialSnapshots.first)
        XCTAssertEqual(partial.phase, .paused)
        XCTAssertEqual(partial.completedPages, 1)
        XCTAssertTrue(partial.isReaderSynchronized)
        let partialStartedCount = await transport.startedCount
        XCTAssertEqual(partialStartedCount, 0)

        let restoredTransport = BackgroundTransportStub(
            stagingRoot: root.appendingPathComponent("Staging")
        )
        let restored = DownloadCoordinator(
            pageNetwork: DownloadNetworkStub(pageCount: 3),
            rootURL: root,
            transport: restoredTransport
        )
        let restoredProgress = await restored.loadReadingProgress(gallery: gallery)
        XCTAssertEqual(restoredProgress?.startPage, 2)
        XCTAssertEqual(restoredProgress?.pageTokens[1], "reader-token-1")
        let restoredPage = try await restored.pageForReading(
            gallery: gallery,
            index: 1,
            synchronizeIfMissing: false
        )
        XCTAssertEqual(restoredPage?.data, jpegData(0x61))
        XCTAssertEqual(restoredPage?.origin, .downloadDirectory)

        try await restored.enqueue(gallery: gallery)
        try await eventually { await restoredTransport.startedCount == 2 }
        let promotedSnapshots = await restored.snapshots()
        let promoted = try XCTUnwrap(promotedSnapshots.first)
        XCTAssertEqual(promoted.completedPages, 1)
        XCTAssertFalse(promoted.isReaderSynchronized)
    }

    func testFullDownloadAdoptsReaderCacheBeforeStartingMissingNetworkPage() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gallery = gallery(gid: 707, pages: 2)
        let cache = DownloadReaderPageStoreStub(pages: [
            0: ReaderPageContent(
                data: jpegData(0x70),
                contentType: "image/jpeg",
                fileExtension: "jpg",
                origin: .cache
            )
        ])
        let network = DownloadNetworkStub(pageCount: 2)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: network,
            readerPageStore: cache,
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))

        try await coordinator.enqueue(gallery: gallery)
        try await eventually {
            let snapshot = await coordinator.snapshots().first
            let startedCount = await transport.startedCount
            return snapshot?.completedPages == 1 && startedCount == 1
        }
        let cachedPage = await cache.page(at: 0)
        let resolvedIndexes = await network.resolvedIndexes()
        XCTAssertNil(cachedPage)
        XCTAssertEqual(resolvedIndexes, [1])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("707-Gallery 707/00000001.jpg").path
        ))

        let taskIdentifiers = await transport.activeTaskIdentifiers()
        let task = try XCTUnwrap(taskIdentifiers.first)
        try await transport.complete(taskIdentifier: task)
        try await eventually { await coordinator.snapshots().first?.phase == .finished }
    }

    func testReaderPreemptsSamePageBackgroundTransferWithoutDuplicateWrite() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gallery = gallery(gid: 808, pages: 1)
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: DownloadNetworkStub(pageCount: 1),
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))
        try await coordinator.enqueue(gallery: gallery)
        try await eventually { await transport.startedCount == 1 }

        let existing = try await coordinator.pageForReading(
            gallery: gallery,
            index: 0,
            synchronizeIfMissing: false
        )
        let activeCount = await transport.activeCount
        XCTAssertNil(existing)
        XCTAssertEqual(activeCount, 0)
        let content = try await coordinator.storePageFromReader(
            gallery: gallery,
            index: 0,
            payload: ReaderPagePayload(
                data: jpegData(0x80),
                contentType: "image/jpeg",
                fileExtension: "jpg"
            ),
            synchronizeIfMissing: false
        )

        XCTAssertEqual(content?.origin, .downloadDirectory)
        let startedCount = await transport.startedCount
        let snapshots = await coordinator.snapshots()
        XCTAssertEqual(startedCount, 1)
        let snapshot = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(snapshot.phase, .finished)
        XCTAssertEqual(snapshot.completedPages, 1)
        XCTAssertFalse(snapshot.isReaderSynchronized)
    }

    func testMaintenanceRestoresDatabaseItemFromPersistentQueueCheckpoint() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SQLiteDataStore(writer: DatabaseWriter())
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )
        let value = gallery(gid: 901, pages: 2)
        try await coordinator.enqueue(gallery: value)
        _ = try await store.deleteDownload(gid: value.gid, deleteDirectoryBinding: true)

        let before = try await coordinator.inspectDownloadStorage()
        XCTAssertEqual(before.count(.missingDownloadItem), 1)

        let result = try await coordinator.restoreMissingDownloads()
        let restored = try await store.download(gid: value.gid)
        let binding = try await store.directoryBinding(gid: value.gid)
        XCTAssertEqual(result.changedCount, 1)
        XCTAssertEqual(restored?.title, value.title)
        XCTAssertEqual(restored?.state, .waiting)
        XCTAssertEqual(binding?.directoryName, "901-Gallery 901")
        XCTAssertEqual(result.report.count(.missingDownloadItem), 0)
    }

    func testStorageMigrationBindingUpdatesDatabaseAndPersistentQueueTogether() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gid: Int64 = 906
        let value = gallery(gid: gid, pages: 1)
        let fileStore = try GalleryDownloadFileStore(rootURL: root)
        let now = Date()
        try await fileStore.save([GalleryDownloadCheckpoint(
            gallery: value,
            phase: .finished,
            priority: 0,
            prefersOriginalImage: false,
            createdAt: now,
            updatedAt: now,
            pages: [DownloadPageCheckpoint(index: 0, phase: .completed)]
        )])
        let store = SQLiteDataStore(writer: DatabaseWriter())
        try await store.upsertDirectoryBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: "906-Gallery 906"
        ))
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        try await coordinator.applyStorageMigrationBinding(
            gid: gid,
            directoryName: "906-Gallery 906",
            smbProfileID: "home-nas"
        )
        var binding = try await store.directoryBinding(gid: gid)
        var checkpoint = try await fileStore.load().first
        XCTAssertEqual(binding?.storageType, DownloadDirectoryBinding.smbStorageType)
        XCTAssertEqual(binding?.storageProfileID, "home-nas")
        XCTAssertEqual(checkpoint?.storageProfileID, "home-nas")
        XCTAssertEqual(checkpoint?.storageCommitted, true)
        XCTAssertEqual(checkpoint?.phase, .finished)
        var manifest = try JSONDecoder().decode(
            GalleryStorageBindingManifest.self,
            from: Data(contentsOf: root.appendingPathComponent(
                "906-Gallery 906/metadata/.storage.json"
            ))
        )
        XCTAssertEqual(manifest.storageType, DownloadDirectoryBinding.smbStorageType)
        XCTAssertEqual(manifest.profileID, "home-nas")

        try await coordinator.applyStorageMigrationBinding(
            gid: gid,
            directoryName: "906-Gallery 906",
            smbProfileID: nil
        )
        binding = try await store.directoryBinding(gid: gid)
        checkpoint = try await fileStore.load().first
        XCTAssertEqual(binding?.storageType, DownloadDirectoryBinding.localStorageType)
        XCTAssertNil(binding?.storageProfileID)
        XCTAssertNil(checkpoint?.storageProfileID)
        XCTAssertEqual(checkpoint?.storageCommitted, true)
        XCTAssertEqual(checkpoint?.phase, .finished)
        manifest = try JSONDecoder().decode(
            GalleryStorageBindingManifest.self,
            from: Data(contentsOf: root.appendingPathComponent(
                "906-Gallery 906/metadata/.storage.json"
            ))
        )
        XCTAssertEqual(manifest.storageType, DownloadDirectoryBinding.localStorageType)
        XCTAssertNil(manifest.profileID)
    }

    func testNASIntegrityRedownloadResetsPagesAndPersistsSMBBinding() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gid: Int64 = 907
        let oldGallery = gallery(gid: gid, pages: 1)
        let refreshedGallery = gallery(gid: gid, pages: 2)
        let fileStore = try GalleryDownloadFileStore(rootURL: root)
        let now = Date()
        try await fileStore.save([GalleryDownloadCheckpoint(
            gallery: oldGallery,
            phase: .finished,
            priority: 4,
            prefersOriginalImage: true,
            createdAt: now,
            updatedAt: now,
            pages: [DownloadPageCheckpoint(index: 0, phase: .completed)],
            storageProfileID: "old-nas",
            storageCommitted: true
        )])
        let originals = root.appendingPathComponent("907/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try jpegData(0x91).write(to: originals.appendingPathComponent("00000001.jpg"))
        let store = SQLiteDataStore(writer: DatabaseWriter())
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        try await coordinator.redownloadForNASIntegrity(
            gallery: refreshedGallery,
            smbProfileID: "home-nas"
        )

        let snapshots = await coordinator.snapshots()
        let snapshot = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(snapshot.gallery.gid, gid)
        XCTAssertEqual(snapshot.phase, .queued)
        XCTAssertEqual(snapshot.completedPages, 0)
        XCTAssertEqual(snapshot.totalPages, 2)
        XCTAssertTrue(snapshot.prefersOriginalImage)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: originals.appendingPathComponent("00000001.jpg").path
        ))
        let loadedCheckpoints = try await fileStore.load()
        let checkpoint = try XCTUnwrap(loadedCheckpoints.first)
        XCTAssertEqual(checkpoint.priority, 4)
        XCTAssertEqual(checkpoint.storageProfileID, "home-nas")
        XCTAssertEqual(checkpoint.storageCommitted, false)
        XCTAssertEqual(checkpoint.pages.map(\.phase), [.pending, .pending])
        let binding = try await store.directoryBinding(gid: gid)
        XCTAssertEqual(binding?.storageType, DownloadDirectoryBinding.smbStorageType)
        XCTAssertEqual(binding?.storageProfileID, "home-nas")
        let manifest = try JSONDecoder().decode(
            GalleryStorageBindingManifest.self,
            from: Data(contentsOf: root.appendingPathComponent(
                "907-Gallery 907/metadata/.storage.json"
            ))
        )
        XCTAssertEqual(manifest.storageType, DownloadDirectoryBinding.smbStorageType)
        XCTAssertEqual(manifest.profileID, "home-nas")
    }

    func testSMBDeletePersistsNASQueueBeforeRemovingLocalDownload() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gid: Int64 = 908
        let value = gallery(gid: gid, pages: 1)
        let fileStore = try GalleryDownloadFileStore(rootURL: root)
        let now = Date()
        try await fileStore.save([GalleryDownloadCheckpoint(
            gallery: value,
            phase: .finished,
            priority: 0,
            prefersOriginalImage: false,
            createdAt: now,
            updatedAt: now,
            pages: [DownloadPageCheckpoint(index: 0, phase: .completed)],
            storageProfileID: "home-nas",
            storageCommitted: true
        )])
        let originals = root.appendingPathComponent("908/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let pageURL = originals.appendingPathComponent("00000001.jpg")
        try jpegData(0x92).write(to: pageURL)
        let store = SQLiteDataStore(writer: DatabaseWriter())
        try await store.upsertDownload(DownloadInfo(gallery: value, state: .finished))
        try await store.upsertDirectoryBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: "908",
            storageType: DownloadDirectoryBinding.smbStorageType,
            storageProfileID: "home-nas"
        ))
        let deletionQueue = DownloadNASDeletionQueueStub(failure: .file(.notWritable))
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            nasDeletionQueue: deletionQueue,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        do {
            try await coordinator.delete(gid: gid)
            XCTFail("Expected durable queue persistence to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .file(.notWritable))
        }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("908/00000001.jpg").path
        ))
        let retainedDownload = try await store.download(gid: gid)
        let retainedBinding = try await store.directoryBinding(gid: gid)
        XCTAssertNotNil(retainedDownload)
        XCTAssertNotNil(retainedBinding)

        await deletionQueue.setFailure(nil)
        try await coordinator.delete(gid: gid)

        let requests = await deletionQueue.requests()
        XCTAssertEqual(requests, [NASDeletionRequest(
            galleryID: gid,
            title: value.title,
            profileID: "home-nas",
            directoryName: "908"
        )])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("908").path))
        let deletedDownload = try await store.download(gid: gid)
        let deletedBinding = try await store.directoryBinding(gid: gid)
        XCTAssertNil(deletedDownload)
        XCTAssertNil(deletedBinding)
        let snapshots = await coordinator.snapshots()
        XCTAssertTrue(snapshots.isEmpty)
    }

    func testMaintenanceCleansOnlyNonRecoverableRedundantDirectory() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let redundant = root.appendingPathComponent("902", isDirectory: true)
        try FileManager.default.createDirectory(
            at: redundant.appendingPathComponent("originals", isDirectory: true),
            withIntermediateDirectories: true
        )
        try jpegData(0x90).write(
            to: redundant.appendingPathComponent("originals/00000001.jpg")
        )
        let store = SQLiteDataStore(writer: DatabaseWriter())
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        let before = try await coordinator.inspectDownloadStorage()
        XCTAssertEqual(before.count(.redundantDirectory), 1)
        XCTAssertGreaterThan(before.reclaimableByteCount, 0)

        let result = try await coordinator.cleanRedundantDownloads()
        XCTAssertEqual(result.changedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: redundant.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("maintenance-v1.json").path
        ))
    }

    func testMaintenanceResetsFinishedItemWhenPageSetIsIncomplete() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gid: Int64 = 903
        let directory = root.appendingPathComponent(String(gid), isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("originals", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("metadata", isDirectory: true),
            withIntermediateDirectories: true
        )
        try jpegData(0x91).write(
            to: directory.appendingPathComponent("originals/00000001.jpg")
        )
        var spider = SpiderInfo(gid: gid, token: "token-903")
        spider.pages = 2
        spider.previewPages = 1
        spider.previewPerPage = 2
        try Data(spider.serialized().utf8).write(
            to: directory.appendingPathComponent("metadata/gallery.ehviewer")
        )
        var finished = DownloadInfo(gallery: gallery(gid: gid, pages: 2))
        finished.state = .finished
        let store = SQLiteDataStore(writer: DatabaseWriter())
        try await store.upsertDownload(finished)
        try await store.upsertDirectoryBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: String(gid)
        ))
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        let before = try await coordinator.inspectDownloadStorage()
        XCTAssertEqual(before.count(.inconsistentPageCount), 1)
        let result = try await coordinator.repairInvalidDownloads()
        let repairedDownload = try await store.download(gid: gid)

        XCTAssertEqual(result.changedCount, 1)
        XCTAssertEqual(repairedDownload?.state, DownloadState.none)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("originals/00000001.jpg").path
        ))
        XCTAssertEqual(result.report.count(.inconsistentPageCount), 0)
    }

    func testMaintenanceNormalizesLegacyDirectoryAndRepairsBinding() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gid: Int64 = 904
        let legacy = root.appendingPathComponent("904-old-title", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        var spider = SpiderInfo(gid: gid, token: "token-904")
        spider.pages = 1
        spider.previewPages = 1
        spider.previewPerPage = 1
        try Data(spider.serialized().utf8).write(to: legacy.appendingPathComponent(".ehviewer"))
        var download = DownloadInfo(gallery: gallery(gid: gid, pages: 1))
        download.state = .none
        let store = SQLiteDataStore(writer: DatabaseWriter())
        try await store.upsertDownload(download)
        try await store.upsertDirectoryBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: "missing-old-name"
        ))
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        let before = try await coordinator.inspectDownloadStorage()
        XCTAssertEqual(before.count(.directoryBindingMismatch), 1)
        let result = try await coordinator.repairDownloadDirectoryBindings()
        let repairedBinding = try await store.directoryBinding(gid: gid)

        XCTAssertEqual(result.changedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: legacy.appendingPathComponent("metadata/gallery.ehviewer").path
        ))
        XCTAssertEqual(repairedBinding?.directoryName, "904-old-title")
    }

    func testMaintenanceFinishesJournaledCleanupAfterRestart() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("905", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let journal: [String: Any] = [
            "version": 1,
            "items": [["directoryName": "905", "trashName": "pending-905"]]
        ]
        try JSONSerialization.data(withJSONObject: journal).write(
            to: root.appendingPathComponent("maintenance-v1.json"),
            options: [.atomic]
        )
        let store = SQLiteDataStore(writer: DatabaseWriter())
        let coordinator = DownloadCoordinator(
            repository: store,
            maintenanceRepository: store,
            rootURL: root,
            transport: BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        )

        _ = try await coordinator.inspectDownloadStorage()

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("maintenance-v1.json").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".MaintenanceTrash").path
        ))
    }

    func testReliabilityBackgroundSuspensionDoesNotStartForegroundPreparation() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: DownloadNetworkStub(pageCount: 2),
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 1))
        try await coordinator.enqueue(gallery: gallery(gid: 9_001, pages: 2))
        try await eventually { await transport.startedCount == 1 }

        await coordinator.suspendScheduling()
        let firstIdentifiers = await transport.activeTaskIdentifiers()
        let firstIdentifier = try XCTUnwrap(firstIdentifiers.first)
        try await transport.complete(taskIdentifier: firstIdentifier)
        try await eventually {
            await coordinator.snapshots().first?.completedPages == 1
        }
        try await Task.sleep(for: .milliseconds(100))
        let suspendedStartCount = await transport.startedCount
        let suspendedActiveCount = await transport.activeCount
        XCTAssertEqual(suspendedStartCount, 1)
        XCTAssertEqual(suspendedActiveCount, 0)

        await coordinator.resumeScheduling()
        try await eventually { await transport.startedCount == 2 }
        let secondIdentifiers = await transport.activeTaskIdentifiers()
        let secondIdentifier = try XCTUnwrap(secondIdentifiers.first)
        try await transport.complete(taskIdentifier: secondIdentifier)
        try await eventually { await coordinator.snapshots().first?.phase == .finished }
    }

    func testReliabilityUltraLargeGalleryBoundsConcurrencyAndMemoryPeak() async throws {
        #if canImport(Darwin)
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pageCount = 12_000
        let transport = BackgroundTransportStub(stagingRoot: root.appendingPathComponent("Staging"))
        let coordinator = DownloadCoordinator(
            pageNetwork: DownloadNetworkStub(pageCount: pageCount),
            rootURL: root,
            transport: transport
        )
        await coordinator.apply(configuration: DownloadConfiguration(maxConcurrentTasks: 3))
        let sampler = PeakResidentMemorySampler()
        await sampler.sample()
        let samplingTask = Task {
            while !Task.isCancelled {
                await sampler.sample()
                try? await Task.sleep(for: .milliseconds(2))
            }
        }

        try await coordinator.enqueue(gallery: gallery(gid: 9_002, pages: pageCount))
        try await eventually(timeout: 5) { await transport.startedCount == 3 }
        await sampler.sample()
        samplingTask.cancel()
        await samplingTask.value

        let snapshots = await coordinator.snapshots()
        let memoryDelta = await sampler.peakDelta
        let peakActiveCount = await transport.peakActiveCount
        print("RELIABILITY_METRIC ultra_large_gallery_pages=\(pageCount) peak_rss_delta_bytes=\(memoryDelta)")
        XCTAssertEqual(snapshots.first?.totalPages, pageCount)
        XCTAssertEqual(peakActiveCount, 3)
        XCTAssertLessThan(
            memoryDelta,
            256 * 1_024 * 1_024,
            "12,000-page queue must stay below the 256 MiB incremental footprint budget"
        )

        try await coordinator.delete(gid: 9_002)
        #else
        throw XCTSkip("Resident-memory sampling requires Darwin task_info")
        #endif
    }

    private func gallery(gid: Int64, pages: Int) -> Gallery {
        var gallery = Gallery(gid: gid)
        gallery.token = "gallery-token-\(gid)"
        gallery.title = "Gallery \(gid)"
        gallery.pages = pages
        return gallery
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadCoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func jpegData(_ marker: UInt8) -> Data {
        Data([0xFF, 0xD8, 0xFF, marker, 0x01, 0x02, 0x03, 0xFF, 0xD9])
    }

    private func eventually(
        timeout: TimeInterval = 2,
        condition: () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(
            domain: "DownloadCoreTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Condition timed out after \(timeout) seconds"]
        )
    }
}

#if canImport(Darwin)
private actor PeakResidentMemorySampler {
    private let baseline = currentResidentMemoryBytes()
    private var peak: UInt64 = 0

    func sample() {
        peak = max(peak, currentResidentMemoryBytes())
    }

    var peakDelta: UInt64 {
        peak > baseline ? peak - baseline : 0
    }
}

private func currentResidentMemoryBytes() -> UInt64 {
    var information = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &information) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(
                mach_task_self_,
                task_flavor_t(TASK_VM_INFO),
                $0,
                &count
            )
        }
    }
    return result == KERN_SUCCESS ? UInt64(information.phys_footprint) : 0
}
#endif

private actor DownloadNetworkStub: ReaderPageNetwork {
    private let pageCount: Int
    private var preferences: [(index: Int, original: Bool)] = []

    init(pageCount: Int) {
        self.pageCount = pageCount
    }

    func fetchTokenPage(gallery: Gallery, previewPage: Int) async throws -> ReaderTokenPage {
        ReaderTokenPage(
            pageCount: pageCount,
            previewPageCount: 1,
            previewPerPage: max(1, pageCount),
            pageTokens: Dictionary(uniqueKeysWithValues: (0..<pageCount).map { ($0, "token-\($0)") })
        )
    }

    func resolvePage(
        gallery: Gallery,
        index: Int,
        pageToken: String,
        previousPageToken: String?,
        showKey: String?,
        forceHTML: Bool,
        prefersOriginal: Bool
    ) async throws -> ReaderResolvedPage {
        preferences.append((index, prefersOriginal))
        return ReaderResolvedPage(
            imageURL: "https://example.test/\(gallery.gid)/\(index).jpg",
            refererURL: "https://example.test/gallery/\(gallery.gid)",
            permitsRedirect: false
        )
    }

    func downloadPage(
        _ page: ReaderResolvedPage,
        progress: @escaping @Sendable (ReaderDownloadProgress) async -> Void
    ) async throws -> ReaderPagePayload {
        throw AppError.unsupported(.backgroundExecution)
    }

    func originalPreferences() -> [Bool] {
        preferences.sorted { $0.index < $1.index }.map(\.original)
    }

    func resolvedIndexes() -> [Int] {
        preferences.map(\.index).sorted()
    }
}

private actor DownloadReaderPageStoreStub: ReaderPageStore {
    private var pages: [Int: ReaderPageContent]

    init(pages: [Int: ReaderPageContent]) {
        self.pages = pages
    }

    func loadPage(gallery: Gallery, index: Int) -> ReaderPageContent? {
        pages[index]
    }

    func storePage(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload
    ) -> ReaderPageContent {
        let content = ReaderPageContent(
            data: payload.data,
            contentType: payload.contentType,
            fileExtension: payload.fileExtension,
            origin: .cache
        )
        pages[index] = content
        return content
    }

    func removePage(gallery: Gallery, index: Int) {
        pages[index] = nil
    }

    func page(at index: Int) -> ReaderPageContent? {
        pages[index]
    }
}

private actor DownloadSMBStorageStub: SMBDownloadStorageBackend {
    private let profileID: String
    private var requests: [SMBDownloadCommitRequest] = []
    private var pages: [Int64: [Int: ReaderPageContent]] = [:]

    init(profileID: String) {
        self.profileID = profileID
    }

    func selectedSMBProfileID() -> String? { profileID }

    func commitDownload(_ request: SMBDownloadCommitRequest) throws {
        let urls = try FileManager.default.contentsOfDirectory(
            at: request.localOriginalsDirectory,
            includingPropertiesForKeys: nil
        ).filter { !$0.hasDirectoryPath }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var stored: [Int: ReaderPageContent] = [:]
        for (index, url) in urls.enumerated() {
            stored[index] = ReaderPageContent(
                data: try Data(contentsOf: url),
                contentType: "image/jpeg",
                fileExtension: url.pathExtension,
                origin: .smb
            )
        }
        pages[request.galleryID] = stored
        requests.append(request)
    }

    func page(
        galleryID: Int64,
        directoryName _: String,
        profileID _: String,
        index: Int
    ) -> ReaderPageContent? {
        pages[galleryID]?[index]
    }

    func deleteDownload(galleryID: Int64, directoryName _: String, profileID _: String) {
        pages[galleryID] = nil
    }

    func resumePendingCommits() -> Bool { true }
    func commitRequests() -> [SMBDownloadCommitRequest] { requests }
    func storedPage(galleryID: Int64, index: Int) -> Data? { pages[galleryID]?[index]?.data }
}

private actor DownloadNASDeletionQueueStub: NASDeletionQueueing {
    private var failure: AppError?
    private var storedRequests: [NASDeletionRequest] = []

    init(failure: AppError? = nil) { self.failure = failure }

    func restoreAfterLaunch() {}
    func snapshot() -> NASDeletionQueueSnapshot { NASDeletionQueueSnapshot() }
    func updates() -> AsyncStream<NASDeletionQueueSnapshot> {
        AsyncStream { continuation in continuation.finish() }
    }
    func enqueue(_ requests: [NASDeletionRequest]) throws {
        if let failure { throw failure }
        storedRequests.append(contentsOf: requests)
    }
    func retryNow() {}
    func performBackgroundMaintenance() -> Bool { storedRequests.isEmpty }
    func suspend() {}
    func setFailure(_ value: AppError?) { failure = value }
    func requests() -> [NASDeletionRequest] { storedRequests }
}

private struct BackgroundStartRecord: Sendable {
    let taskIdentifier: Int
    let job: BackgroundTransferJob
    let resumeData: Data?
}

private actor BackgroundTransportStub: BackgroundPageTransport {
    static let resumeData = Data("paused-resume-data".utf8)

    private let stagingRoot: URL
    private let emitsCancellationOnCancel: Bool
    private let stream: AsyncStream<BackgroundTransferEvent>
    private let continuation: AsyncStream<BackgroundTransferEvent>.Continuation
    private var nextIdentifier = 1
    private var active: [Int: BackgroundTransferJob] = [:]
    private var starts: [BackgroundStartRecord] = []
    private var peak = 0

    init(stagingRoot: URL, emitsCancellationOnCancel: Bool = false) {
        self.stagingRoot = stagingRoot
        self.emitsCancellationOnCancel = emitsCancellationOnCancel
        let pair = AsyncStream<BackgroundTransferEvent>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    }

    func events() async -> AsyncStream<BackgroundTransferEvent> { stream }

    func existingTasks() async -> [BackgroundTransferTask] {
        active.map { BackgroundTransferTask(taskIdentifier: $0.key, job: $0.value) }
    }

    func start(
        request: URLRequest,
        job: BackgroundTransferJob,
        resumeData: Data?
    ) async -> Int {
        let identifier = nextIdentifier
        nextIdentifier += 1
        active[identifier] = job
        starts.append(BackgroundStartRecord(
            taskIdentifier: identifier,
            job: job,
            resumeData: resumeData
        ))
        peak = max(peak, active.count)
        return identifier
    }

    func pause(taskIdentifier: Int) async -> Data? {
        guard active.removeValue(forKey: taskIdentifier) != nil else { return nil }
        return Self.resumeData
    }

    func cancel(taskIdentifier: Int) async {
        guard let job = active.removeValue(forKey: taskIdentifier) else { return }
        if emitsCancellationOnCancel {
            continuation.yield(.failed(
                taskIdentifier: taskIdentifier,
                job: job,
                resumeData: nil,
                errorCode: NSURLErrorCancelled
            ))
        }
    }

    var startedCount: Int { starts.count }
    var activeCount: Int { active.count }
    var peakActiveCount: Int { peak }

    func activeTaskIdentifiers() -> [Int] {
        active.keys.sorted()
    }

    func lastStart() -> BackgroundStartRecord? {
        starts.last
    }

    func complete(taskIdentifier: Int) throws {
        guard let job = active.removeValue(forKey: taskIdentifier) else {
            throw AppError.file(.notFound)
        }
        let stagedURL = stagingRoot.appendingPathComponent(
            "page-\(taskIdentifier)-\(UUID().uuidString).jpg"
        )
        try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
            .write(to: stagedURL)
        continuation.yield(.completed(
            taskIdentifier: taskIdentifier,
            job: job,
            stagedFileURL: stagedURL,
            response: BackgroundTransferResponse(
                statusCode: 200,
                finalURL: job.sourceURL,
                mimeType: "image/jpeg",
                expectedByteCount: 10
            )
        ))
    }

    func fail(taskIdentifier: Int, errorCode: Int, resumeData: Data?) {
        guard let job = active.removeValue(forKey: taskIdentifier) else { return }
        continuation.yield(.failed(
            taskIdentifier: taskIdentifier,
            job: job,
            resumeData: resumeData,
            errorCode: errorCode
        ))
    }
}

private final class RemoteDownloadURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = Data("torrent bytes".utf8)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": String(data.count)]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
