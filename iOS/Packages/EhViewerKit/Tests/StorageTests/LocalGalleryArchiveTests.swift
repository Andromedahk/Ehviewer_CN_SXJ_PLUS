import Domain
import Foundation
import XCTest
@testable import Storage

final class LocalGalleryArchiveTests: XCTestCase {
    func testCreatesOneValidatedZIPPerLocalFinishedGallery() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let firstPage = Data("first-page".utf8)
        let secondPage = Data("second-page".utf8)
        try seedGallery(
            root: fixture.downloads,
            directory: "101",
            files: ["00000010.png": secondPage, "00000002.jpg": firstPage]
        )
        try seedGallery(
            root: fixture.downloads,
            directory: "102",
            files: ["00000001.webp": Data("third-page".utf8)]
        )
        var first = Gallery(gid: 101)
        first.title = "  A/B:C*D?\"<E>|\u{0001}  "
        var second = Gallery(gid: 102)
        second.title = String(repeating: "长标题", count: 100)
        var remote = Gallery(gid: 103)
        remote.title = "NAS"
        var unfinished = Gallery(gid: 104)
        unfinished.title = "Incomplete"
        let repository = ArchiveRepository(
            downloads: [
                DownloadInfo(gallery: first, state: .finished),
                DownloadInfo(gallery: second, state: .finished),
                DownloadInfo(gallery: remote, state: .finished),
                DownloadInfo(gallery: unfinished, state: .downloading)
            ],
            bindings: [
                DownloadDirectoryBinding(gid: 101, directoryName: "101"),
                DownloadDirectoryBinding(gid: 102, directoryName: "102"),
                DownloadDirectoryBinding(
                    gid: 103,
                    directoryName: "103",
                    storageType: DownloadDirectoryBinding.smbStorageType,
                    storageProfileID: "nas"
                ),
                DownloadDirectoryBinding(gid: 104, directoryName: "104")
            ]
        )
        let coordinator = makeCoordinator(fixture: fixture, repository: repository)

        try await coordinator.start()
        try await eventually { await coordinator.snapshot()?.state == .completed }

        let currentSnapshot = await coordinator.snapshot()
        let snapshot = try XCTUnwrap(currentSnapshot)
        XCTAssertEqual(snapshot.galleries.map(\.gid), [101, 102])
        XCTAssertEqual(snapshot.completedGalleryCount, 2)
        XCTAssertEqual(snapshot.fractionCompleted, 1, accuracy: 0.0001)
        for gallery in snapshot.galleries {
            XCTAssertLessThanOrEqual(gallery.archiveFileName.utf8.count, 220)
            XCTAssertFalse(gallery.archiveFileName.contains("/"))
            XCTAssertFalse(gallery.archiveFileName.contains(":"))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: fixture.destination.appendingPathComponent(gallery.archiveFileName).path
            ))
        }

        let firstArchive = fixture.destination.appendingPathComponent(
            try XCTUnwrap(snapshot.galleries.first).archiveFileName
        )
        let container = try ZIPArchiveContainer(url: firstArchive)
        let entries = await container.entries()
        let loadedFirstPage = try await container.readEntry(at: "00000002.jpg")
        let loadedSecondPage = try await container.readEntry(at: "00000010.png")
        XCTAssertEqual(entries.map(\.path), ["00000002.jpg", "00000010.png"])
        XCTAssertEqual(loadedFirstPage, firstPage)
        XCTAssertEqual(loadedSecondPage, secondPage)
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: fixture.destination,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.contains("ehviewer.part")
            || $0.lastPathComponent.contains("ehviewer.old") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testRejectsQueueBeforeWritingWhenRemainingSpaceIsInsufficient() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try seedGallery(
            root: fixture.downloads,
            directory: "201",
            files: ["00000001.jpg": Data(repeating: 7, count: 4_096)]
        )
        let repository = ArchiveRepository(
            downloads: [finishedDownload(gid: 201, title: "Needs space")],
            bindings: [DownloadDirectoryBinding(gid: 201, directoryName: "201")]
        )
        let coordinator = LocalGalleryArchiveCoordinator(
            repository: repository,
            localDownloadRoot: fixture.downloads,
            destinationRoot: fixture.destination,
            stateRoot: fixture.state,
            minimumFreeSpaceReserve: 0,
            capacityProvider: { _ in 1_024 }
        )

        do {
            try await coordinator.start()
            XCTFail("Expected the preflight space check to reject the queue")
        } catch {
            XCTAssertEqual(error as? AppError, .storageFull)
        }
        let currentSnapshot = await coordinator.snapshot()
        let snapshot = try XCTUnwrap(currentSnapshot)
        XCTAssertEqual(snapshot.state, .failed)
        XCTAssertEqual(snapshot.currentGalleryID, 201)
        XCTAssertEqual(snapshot.galleries.first?.state, .failed)
        XCTAssertGreaterThan(snapshot.requiredCapacity ?? 0, snapshot.availableCapacity ?? 0)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fixture.destination.appendingPathComponent(
                try XCTUnwrap(snapshot.galleries.first?.archiveFileName)
            ).path
        ))
    }

    func testInterruptedArchiveRestoresPausedThenRebuildsOnlyCurrentZIP() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let page = Data("restored-page".utf8)
        try seedGallery(
            root: fixture.downloads,
            directory: "301",
            files: ["00000001.jpg": page]
        )
        let title = "Interrupted"
        let fileName = LocalGalleryArchiveCoordinator.archiveFileName(gid: 301, title: title)
        let gallery = LocalGalleryArchiveGallerySnapshot(
            gid: 301,
            title: title,
            directoryName: "301",
            archiveFileName: fileName,
            state: .archiving,
            totalFiles: 1,
            archivedFiles: 0,
            totalBytes: Int64(page.count),
            archivedBytes: 4,
            currentFile: "00000001.jpg"
        )
        let interrupted = LocalGalleryArchiveSnapshot(
            state: .running,
            galleries: [gallery],
            currentGalleryID: 301
        )
        try FileManager.default.createDirectory(at: fixture.state, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: fixture.destination,
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(TestArchiveEnvelope(snapshot: interrupted)).write(
            to: fixture.state.appendingPathComponent("task-v1.json"),
            options: [.atomic]
        )
        let part = fixture.destination.appendingPathComponent(".\(fileName).ehviewer.part")
        let final = fixture.destination.appendingPathComponent(fileName)
        let backup = final.appendingPathExtension("ehviewer.old")
        try Data("partial".utf8).write(to: part)
        try Data("previous-complete".utf8).write(to: backup)
        let repository = ArchiveRepository(
            downloads: [finishedDownload(gid: 301, title: title)],
            bindings: [DownloadDirectoryBinding(gid: 301, directoryName: "301")]
        )
        let restored = makeCoordinator(fixture: fixture, repository: repository)

        await restored.restoreAfterLaunch()
        let restoredSnapshot = await restored.snapshot()
        let paused = try XCTUnwrap(restoredSnapshot)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(paused.galleries.first?.state, .pending)
        XCTAssertEqual(paused.galleries.first?.archivedBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        XCTAssertEqual(try Data(contentsOf: final), Data("previous-complete".utf8))

        try await restored.resume()
        try await eventually { await restored.snapshot()?.state == .completed }
        let archive = try ZIPArchiveContainer(url: final)
        let loadedPage = try await archive.readEntry(at: "00000001.jpg")
        XCTAssertEqual(loadedPage, page)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testCancelPersistsTerminalStateAndCleansInterruptedPart() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try seedGallery(
            root: fixture.downloads,
            directory: "401",
            files: ["00000001.jpg": Data("cancel".utf8)]
        )
        let repository = ArchiveRepository(
            downloads: [finishedDownload(gid: 401, title: "Cancel")],
            bindings: [DownloadDirectoryBinding(gid: 401, directoryName: "401")]
        )
        let coordinator = makeCoordinator(fixture: fixture, repository: repository)
        try await coordinator.start()
        await coordinator.pause()
        let pausedSnapshot = await coordinator.snapshot()
        let fileName = try XCTUnwrap(pausedSnapshot?.galleries.first?.archiveFileName)
        let part = fixture.destination.appendingPathComponent(".\(fileName).ehviewer.part")
        try Data("partial".utf8).write(to: part)

        await coordinator.cancel()

        let cancelledSnapshot = await coordinator.snapshot()
        XCTAssertEqual(cancelledSnapshot?.state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        let restarted = makeCoordinator(fixture: fixture, repository: repository)
        await restarted.restoreAfterLaunch()
        let restartedSnapshot = await restarted.snapshot()
        XCTAssertEqual(restartedSnapshot?.state, .cancelled)
    }

    private struct Fixture {
        var root: URL
        var downloads: URL
        var destination: URL
        var state: URL
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalGalleryArchiveTests-\(UUID().uuidString)", isDirectory: true)
        let fixture = Fixture(
            root: root,
            downloads: root.appendingPathComponent("Downloads", isDirectory: true),
            destination: root.appendingPathComponent("Gallery Archives", isDirectory: true),
            state: root.appendingPathComponent("State", isDirectory: true)
        )
        try FileManager.default.createDirectory(
            at: fixture.downloads,
            withIntermediateDirectories: true
        )
        return fixture
    }

    private func makeCoordinator(
        fixture: Fixture,
        repository: ArchiveRepository
    ) -> LocalGalleryArchiveCoordinator {
        LocalGalleryArchiveCoordinator(
            repository: repository,
            localDownloadRoot: fixture.downloads,
            destinationRoot: fixture.destination,
            stateRoot: fixture.state,
            minimumFreeSpaceReserve: 0,
            capacityProvider: { _ in Int64.max }
        )
    }

    private func seedGallery(
        root: URL,
        directory: String,
        files: [String: Data]
    ) throws {
        let originals = root
            .appendingPathComponent(directory, isDirectory: true)
            .appendingPathComponent("originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        for (name, data) in files {
            try data.write(to: originals.appendingPathComponent(name))
        }
        let metadata = root
            .appendingPathComponent(directory, isDirectory: true)
            .appendingPathComponent("metadata", isDirectory: true)
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try Data("ignored".utf8).write(to: metadata.appendingPathComponent("gallery.ehviewer"))
    }

    private func finishedDownload(gid: Int64, title: String) -> DownloadInfo {
        var gallery = Gallery(gid: gid)
        gallery.title = title
        return DownloadInfo(gallery: gallery, state: .finished)
    }

    private func eventually(
        timeout: TimeInterval = 3,
        condition: @escaping () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Condition was not met before timeout")
    }
}

private struct TestArchiveEnvelope: Codable {
    var version = 1
    var snapshot: LocalGalleryArchiveSnapshot
}

private actor ArchiveRepository: DownloadMaintenanceRepository {
    private var storedDownloads: [DownloadInfo]
    private var storedBindings: [DownloadDirectoryBinding]

    init(downloads: [DownloadInfo], bindings: [DownloadDirectoryBinding]) {
        storedDownloads = downloads
        storedBindings = bindings
    }

    func maintenanceDownloads() async throws -> [DownloadInfo] { storedDownloads }
    func maintenanceDirectoryBindings() async throws -> [DownloadDirectoryBinding] {
        storedBindings
    }
    func restoreDownload(
        _ download: DownloadInfo,
        directoryBinding: DownloadDirectoryBinding
    ) async throws {
        storedDownloads.removeAll { $0.gid == download.gid }
        storedDownloads.append(download)
        storedBindings.removeAll { $0.gid == directoryBinding.gid }
        storedBindings.append(directoryBinding)
    }
    func updateDownloadState(gid: Int64, state: DownloadState) async throws -> Bool {
        guard let index = storedDownloads.firstIndex(where: { $0.gid == gid }) else { return false }
        storedDownloads[index].state = state
        return true
    }
    func deleteMaintenanceDirectoryBinding(gid: Int64) async throws -> Bool {
        let count = storedBindings.count
        storedBindings.removeAll { $0.gid == gid }
        return storedBindings.count != count
    }
}
